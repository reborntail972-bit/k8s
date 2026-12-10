<#
.SYNOPSIS
    Cree le Secret permettant au cluster de tirer les images du depot prive.

.DESCRIPTION
    Les noeuds du cluster ne partagent pas l'authentification "docker login" de
    votre poste. Sans ce Secret, les pods qui utilisent une image d'un depot
    PRIVE restent indefiniment en ImagePullBackOff avec une erreur
    d'authentification.

    Le Secret est de type kubernetes.io/dockerconfigjson et son nom doit
    correspondre a global.imagePullSecrets des values du chart
    (par defaut : dockerhub-dotnetgigs).

    Cas particulier d'Azure Container Registry : ce script devient inutile si
    le registre est attache au cluster AKS, l'identite managee du cluster
    servant alors a l'authentification :
        az aks update -n <cluster> -g <groupe> --attach-acr <registre>

.PARAMETER Registry
    Serveur du registre. Pour Docker Hub, utiliser https://index.docker.io/v1/
    (et non docker.io/moncompte : c'est le SERVEUR qui est attendu ici, pas le
    depot).

.PARAMETER Username
    Identifiant du registre.

.PARAMETER Password
    Mot de passe ou jeton d'acces. Si omis, le script le demande de maniere
    masquee. Preferez un jeton d'acces personnel a votre mot de passe de compte.

.PARAMETER Namespace
    Namespace ou creer le Secret. Defaut : dotnetgigs

.PARAMETER SecretName
    Nom du Secret. Defaut : dockerhub-dotnetgigs

.EXAMPLE
    .\scripts\create-pull-secret.ps1 -Username moncompte
    Secret pour Docker Hub, mot de passe demande de maniere masquee.

.EXAMPLE
    .\scripts\create-pull-secret.ps1 -Registry monregistre.azurecr.io -Username <appId> -Context mon-aks
#>
[CmdletBinding()]
param(
    [string]$Registry = "https://index.docker.io/v1/",

    [Parameter(Mandatory = $true)]
    [string]$Username,

    [string]$Password = "",
    [string]$Namespace = "dotnetgigs",
    [string]$SecretName = "dockerhub-dotnetgigs",
    [string]$Context = ""
)

$ErrorActionPreference = "Stop"

$k = @()
if ($Context) { $k += @("--context", $Context) }

# Le mot de passe n'est jamais affiche ni passe en clair sur la ligne de
# commande (ou il resterait dans l'historique du shell).
if (-not $Password) {
    $secure = Read-Host -Prompt "Mot de passe ou jeton d'acces pour $Username" -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        $Password = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

if (-not $Password) { throw "Mot de passe vide : abandon." }

$nsExists = kubectl @k get namespace $Namespace --ignore-not-found -o name 2>$null
if (-not $nsExists) {
    Write-Host "Creation du namespace $Namespace" -ForegroundColor DarkGray
    kubectl @k create namespace $Namespace | Out-Null
}

# --dry-run=client | apply rend l'operation idempotente : on peut relancer le
# script pour mettre a jour les identifiants sans erreur "AlreadyExists".
Write-Host "Creation du Secret $Namespace/$SecretName" -ForegroundColor Cyan
kubectl @k create secret docker-registry $SecretName `
    --docker-server=$Registry `
    --docker-username=$Username `
    --docker-password=$Password `
    --namespace $Namespace `
    --dry-run=client -o yaml | kubectl @k apply -f -

if ($LASTEXITCODE -ne 0) { throw "Echec de la creation du Secret" }

$Password = $null

Write-Host ""
Write-Host "Secret '$SecretName' pret." -ForegroundColor Green
Write-Host "Verifiez qu'il est bien reference dans les values du chart :" -ForegroundColor DarkGray
Write-Host "  global.imagePullSecrets:" -ForegroundColor DarkGray
Write-Host "    - name: $SecretName" -ForegroundColor DarkGray
Write-Host ""
