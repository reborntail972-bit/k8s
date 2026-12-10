<#
.SYNOPSIS
    Genere un certificat SSL auto-signe et cree le Secret TLS du cluster.

.DESCRIPTION
    Exigence de l'enonce : les applications ne doivent etre accessibles depuis
    l'exterieur qu'en HTTPS, avec un certificat auto-signe associe au cluster.

    Le certificat est genere avec OpenSSL execute DANS UN CONTENEUR : aucune
    installation d'OpenSSL n'est requise sur la machine Windows, et le resultat
    est identique sur tous les postes du groupe.

    Le certificat porte un SAN (Subject Alternative Name). C'est obligatoire :
    depuis 2017, les navigateurs et curl ignorent le Common Name et rejettent
    un certificat sans SAN correspondant au nom demande.

    La cle privee est ecrite dans un repertoire temporaire puis SUPPRIMEE : elle
    n'est jamais versionnee dans Git. Seul le cluster la conserve, dans le
    Secret.

.PARAMETER Host
    Nom DNS a proteger. Defaut : dotnetgigs.localhost

.PARAMETER Namespace
    Namespace ou creer le Secret. Defaut : dotnetgigs

.PARAMETER SecretName
    Nom du Secret TLS. Doit correspondre a ingress.tls.secretName des values.

.PARAMETER Context
    Contexte kubectl cible. Defaut : le contexte courant.

.PARAMETER Days
    Duree de validite. Defaut : 365 jours.

.EXAMPLE
    .\scripts\generate-tls-cert.ps1
    Certificat pour dotnetgigs.localhost dans le namespace dotnetgigs.

.EXAMPLE
    .\scripts\generate-tls-cert.ps1 -DnsName dotnetgigs.20.1.2.3.nip.io -Context mon-aks
#>
[CmdletBinding()]
param(
    [string]$DnsName = "dotnetgigs.localhost",
    [string]$Namespace = "dotnetgigs",
    [string]$SecretName = "dotnetgigs-tls",
    [string]$Context = "",
    [int]$Days = 365
)

$ErrorActionPreference = "Stop"

$kubectlArgs = @()
if ($Context) { $kubectlArgs += @("--context", $Context) }

# Repertoire temporaire dedie : la cle privee ne doit pas atterrir dans le depot.
$workDir = Join-Path ([System.IO.Path]::GetTempPath()) ("dotnetgigs-tls-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Force -Path $workDir | Out-Null

try {
    Write-Host ""
    Write-Host "Generation du certificat auto-signe pour '$DnsName' ($Days jours)" -ForegroundColor Cyan

    # Conversion du chemin Windows en chemin accepte par le montage Docker.
    $mount = $workDir -replace '\\', '/'

    $opensslCmd = @"
openssl req -x509 -nodes -newkey rsa:2048 -sha256 -days $Days \
  -keyout /out/tls.key -out /out/tls.crt \
  -subj "/C=FR/O=Ynov/OU=Projet Conteneurisation/CN=$DnsName" \
  -addext "subjectAltName=DNS:$DnsName,DNS:*.$DnsName" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth"
"@

    # --entrypoint sh est indispensable : l'image alpine/openssl a "openssl"
    # comme point d'entree, donc sans cela "sh -c ..." serait interprete comme
    # une sous-commande d'openssl ("Invalid command 'sh'").
    docker run --rm --entrypoint sh -v "${mount}:/out" alpine/openssl:latest -c $opensslCmd
    if ($LASTEXITCODE -ne 0) { throw "Echec de la generation du certificat par OpenSSL" }

    $crt = Join-Path $workDir "tls.crt"
    $key = Join-Path $workDir "tls.key"
    if (-not (Test-Path $crt) -or -not (Test-Path $key)) {
        throw "Certificat ou cle absents apres generation"
    }

    Write-Host "  certificat genere" -ForegroundColor DarkGray

    # Le namespace doit exister avant le Secret.
    $nsExists = kubectl @kubectlArgs get namespace $Namespace --ignore-not-found -o name 2>$null
    if (-not $nsExists) {
        Write-Host "  creation du namespace $Namespace" -ForegroundColor DarkGray
        kubectl @kubectlArgs create namespace $Namespace | Out-Null
    }

    # --dry-run=client | apply rend l'operation idempotente : on peut relancer
    # le script pour renouveler le certificat sans erreur "AlreadyExists".
    Write-Host "  creation du Secret $Namespace/$SecretName" -ForegroundColor DarkGray
    kubectl @kubectlArgs create secret tls $SecretName `
        --cert=$crt --key=$key `
        --namespace $Namespace `
        --dry-run=client -o yaml | kubectl @kubectlArgs apply -f -
    if ($LASTEXITCODE -ne 0) { throw "Echec de la creation du Secret TLS" }

    Write-Host ""
    Write-Host "Secret TLS '$SecretName' pret dans le namespace '$Namespace'." -ForegroundColor Green
    Write-Host "Le certificat etant auto-signe, le navigateur affichera un avertissement : c'est normal." -ForegroundColor DarkGray
    Write-Host ""
}
finally {
    # La cle privee ne survit pas au script.
    if (Test-Path $workDir) {
        Remove-Item -Recurse -Force $workDir
    }
}
