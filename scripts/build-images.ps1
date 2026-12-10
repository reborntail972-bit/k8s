<#
.SYNOPSIS
    Construit les cinq images de conteneur du projet DotNetGigs.

.DESCRIPTION
    Les noms d'images produits correspondent exactement a ceux attendus par le
    chart Helm (charts/dotnetgigs/values.yaml) :

        dotnetgigs/web:<tag>
        dotnetgigs/jobs-api:<tag>
        dotnetgigs/applicants-api:<tag>
        dotnetgigs/identity-api:<tag>
        dotnetgigs/sql-data:<tag>

    Les noms de l'enonce contiennent des points (jobs.api). Ils sont convertis
    en tirets car un nom de Service Kubernetes ne peut pas contenir de point
    (RFC 1035), et on garde la meme convention pour les images afin que tout
    reste coherent.

    Le tag "latest" est volontairement evite : avec latest, Kubernetes force
    imagePullPolicy a Always, ce qui casse le mode "images locales" utilise avec
    kind.

.PARAMETER Tag
    Tag applique aux images. Defaut : 1.0.0 (doit correspondre a appVersion du
    chart).

.PARAMETER Registry
    Prefixe de registre, par exemple "docker.io/moncompte". Si fourni, les
    images sont AUSSI taguees <Registry>/dotnetgigs/<service>:<Tag>, pret pour
    scripts/push-images.ps1. Laisser vide pour un deploiement kind local.

.EXAMPLE
    .\scripts\build-images.ps1
    Construit les images locales en 1.0.0 (deploiement kind).

.EXAMPLE
    .\scripts\build-images.ps1 -Registry docker.io/moncompte -Tag 1.0.1
    Construit et tague pour un envoi vers Docker Hub.
#>
[CmdletBinding()]
param(
    [string]$Tag = "1.0.0",
    [string]$Registry = ""
)

$ErrorActionPreference = "Stop"

# Racine du depot, deduite de l'emplacement du script : le script fonctionne
# donc quel que soit le repertoire courant.
$RepoRoot = Split-Path -Parent $PSScriptRoot
$AppRoot = Join-Path $RepoRoot "appscore"

if (-not (Test-Path $AppRoot)) {
    throw "Repertoire des sources introuvable : $AppRoot"
}

# Nom d'image -> Dockerfile + contexte de build.
# Les quatre applications .NET partagent le contexte racine "appscore" car
# leurs Dockerfile copient aussi les projets communs de Foundation/.
$Images = @(
    @{ Name = "dotnetgigs/web";            Dockerfile = "Web/Dockerfile";                     Context = $AppRoot }
    @{ Name = "dotnetgigs/jobs-api";       Dockerfile = "Services/Jobs.Api/Dockerfile";       Context = $AppRoot }
    @{ Name = "dotnetgigs/applicants-api"; Dockerfile = "Services/Applicants.Api/Dockerfile"; Context = $AppRoot }
    @{ Name = "dotnetgigs/identity-api";   Dockerfile = "Services/Identity.Api/Dockerfile";   Context = $AppRoot }
    @{ Name = "dotnetgigs/sql-data";       Dockerfile = "Dockerfile";                         Context = (Join-Path $AppRoot "Database") }
)

Write-Host ""
Write-Host "Construction des images  tag=$Tag  registre=$(if ($Registry) { $Registry } else { '(local)' })" -ForegroundColor Cyan
Write-Host ""

$built = @()

foreach ($img in $Images) {
    $local = "$($img.Name):$Tag"
    $dockerfilePath = Join-Path $img.Context $img.Dockerfile

    if (-not (Test-Path $dockerfilePath)) {
        throw "Dockerfile introuvable : $dockerfilePath"
    }

    Write-Host "  -> $local" -ForegroundColor Yellow
    docker build --file $dockerfilePath --tag $local $img.Context
    if ($LASTEXITCODE -ne 0) {
        throw "Echec de la construction de $local"
    }

    $built += $local

    if ($Registry) {
        $remote = "$($Registry.TrimEnd('/'))/$local"
        docker tag $local $remote
        if ($LASTEXITCODE -ne 0) { throw "Echec du tag $remote" }
        Write-Host "     tague : $remote" -ForegroundColor DarkGray
        $built += $remote
    }
}

Write-Host ""
Write-Host "Images construites :" -ForegroundColor Green
docker images --filter "reference=dotnetgigs/*:$Tag" --format "  {{.Repository}}:{{.Tag}}  {{.Size}}"

Write-Host ""
Write-Host "Etape suivante :" -ForegroundColor Cyan
if ($Registry) {
    Write-Host "  .\scripts\push-images.ps1 -Registry $Registry -Tag $Tag"
} else {
    Write-Host "  .\scripts\load-images-kind.ps1 -Tag $Tag"
}
Write-Host ""
