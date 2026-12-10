<#
.SYNOPSIS
    Injecte les images locales dans les noeuds du cluster kind.

.DESCRIPTION
    Un cluster kind utilise son propre containerd, independant du daemon Docker
    de la machine. Une image presente dans "docker images" n'est donc PAS
    visible par le kubelet : sans cette etape, les pods restent en
    ErrImageNeverPull ou ImagePullBackOff.

    "kind load docker-image" copie l'image depuis Docker vers le containerd de
    chaque noeud du cluster. C'est l'alternative a un registre pour le
    developpement local : beaucoup plus rapide qu'un push/pull vers Docker Hub.

    A noter : apres une RECONSTRUCTION d'image avec le meme tag, il faut
    recharger l'image puis forcer le redemarrage des pods, car le kubelet voit
    un tag identique et ne retire rien :
        kubectl -n dotnetgigs rollout restart deployment

.PARAMETER Tag
    Tag des images a charger. Defaut : 1.0.0

.PARAMETER ClusterName
    Nom du cluster kind. Defaut : dotnetgigs

.PARAMETER IncludePublic
    Precharge aussi redis et rabbitmq dans les noeuds (utile hors ligne).

    DESACTIVE PAR DEFAUT a cause d'une limite de kind : "kind load" importe les
    images avec --all-platforms, alors que Docker ne conserve localement que les
    blobs de la plateforme courante d'une image multi-architecture. L'import
    echoue alors avec "content digest ... not found".

    Par defaut, redis et rabbitmq sont donc tires normalement depuis Docker Hub
    par le kubelet de chaque noeud, ce qui fonctionne sans contournement.
    Pour les precharger malgre tout, il faut d'abord forcer une image
    mono-plateforme :
        docker pull --platform linux/amd64 redis:7-alpine
#>
[CmdletBinding()]
param(
    [string]$Tag = "1.0.0",
    [string]$ClusterName = "dotnetgigs",
    [switch]$IncludePublic
)

$ErrorActionPreference = "Stop"

$Images = @(
    "dotnetgigs/web:$Tag"
    "dotnetgigs/jobs-api:$Tag"
    "dotnetgigs/applicants-api:$Tag"
    "dotnetgigs/identity-api:$Tag"
    "dotnetgigs/sql-data:$Tag"
)

# Images publiques : prechargement optionnel seulement (voir -IncludePublic).
$PublicImages = @(
    "redis:7-alpine"
    "rabbitmq:3-management"
)
if (-not $IncludePublic) { $PublicImages = @() }

$existing = kind get clusters 2>$null
if ($LASTEXITCODE -ne 0 -or $existing -notcontains $ClusterName) {
    throw "Cluster kind '$ClusterName' introuvable. Creez-le avec : kind create cluster --config infra/kind/kind-cluster.yaml"
}

Write-Host ""
Write-Host "Chargement des images dans le cluster kind '$ClusterName'" -ForegroundColor Cyan
Write-Host ""

foreach ($img in $PublicImages) {
    # Les images publiques peuvent etre absentes du daemon local : on les tire
    # d'abord, en forcant linux/amd64 pour obtenir une image mono-plateforme
    # importable par kind.
    $null = docker image inspect $img 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  tirage de $img (linux/amd64) ..." -ForegroundColor DarkGray
        docker pull --platform linux/amd64 $img | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Echec du tirage de $img" }
    }
}

foreach ($img in ($Images + $PublicImages)) {
    $null = docker image inspect $img 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Image absente du daemon Docker : $img`nConstruisez-la d'abord : .\scripts\build-images.ps1 -Tag $Tag"
    }

    Write-Host "  -> $img" -ForegroundColor Yellow
    kind load docker-image $img --name $ClusterName
    if ($LASTEXITCODE -ne 0) { throw "Echec du chargement de $img" }
}

Write-Host ""
Write-Host "Images disponibles dans les noeuds du cluster." -ForegroundColor Green
Write-Host ""
