<#
.SYNOPSIS
    Envoie les images du projet vers le depot d'images PRIVE.

.DESCRIPTION
    Exigence de l'enonce : "Les images devront par la suite etre envoyees vers
    un repo d'images prive (dockerhub ou azure)".

    Le script verifie d'abord que vous etes authentifie, puis pousse les cinq
    images du projet. Les images publiques (redis, rabbitmq) ne sont PAS
    poussees : elles sont tirees directement depuis Docker Hub public.

    IMPORTANT - depots prives sur Docker Hub :
    Un "docker push" cree le depot en PUBLIC par defaut. Pour qu'il soit prive,
    il faut soit creer le depot a l'avance en prive depuis l'interface web de
    Docker Hub, soit basculer sa visibilite ensuite. Le script le rappelle en
    fin d'execution.

.PARAMETER Registry
    Prefixe du registre. Exemples :
      docker.io/moncompte          (Docker Hub)
      monregistre.azurecr.io       (Azure Container Registry)

.PARAMETER Tag
    Tag des images a pousser. Defaut : 1.0.0

.EXAMPLE
    docker login
    .\scripts\push-images.ps1 -Registry docker.io/moncompte

.EXAMPLE
    az acr login --name monregistre
    .\scripts\push-images.ps1 -Registry monregistre.azurecr.io
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Registry,

    [string]$Tag = "1.0.0"
)

$ErrorActionPreference = "Stop"

$Services = @("web", "jobs-api", "applicants-api", "identity-api", "sql-data")
$prefix = $Registry.TrimEnd('/')

Write-Host ""
Write-Host "Envoi des images vers $prefix (tag $Tag)" -ForegroundColor Cyan
Write-Host ""

# Verification de l'authentification : sans cela l'echec n'arrive qu'au premier
# push, apres plusieurs minutes de televersement inutile.
$cfgPath = Join-Path $env:USERPROFILE ".docker\config.json"
if (-not (Test-Path $cfgPath)) {
    throw "Aucune configuration Docker trouvee. Authentifiez-vous d'abord :`n  docker login"
}

foreach ($svc in $Services) {
    $local = "dotnetgigs/${svc}:${Tag}"
    $remote = "$prefix/dotnetgigs/${svc}:${Tag}"

    $null = docker image inspect $local 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Image locale absente : $local`nConstruisez-la d'abord : .\scripts\build-images.ps1 -Tag $Tag"
    }

    Write-Host "  tag   $remote" -ForegroundColor DarkGray
    docker tag $local $remote
    if ($LASTEXITCODE -ne 0) { throw "Echec du tag de $remote" }

    Write-Host "  push  $remote" -ForegroundColor Yellow
    docker push $remote
    if ($LASTEXITCODE -ne 0) {
        throw "Echec de l'envoi de $remote`nVerifiez que vous etes authentifie (docker login) et que le depot existe."
    }
}

Write-Host ""
Write-Host "Les 5 images ont ete poussees." -ForegroundColor Green
Write-Host ""
Write-Host "A VERIFIER - visibilite des depots :" -ForegroundColor Yellow
Write-Host "  Un push cree un depot PUBLIC par defaut sur Docker Hub." -ForegroundColor DarkGray
Write-Host "  Passez chaque depot en prive : hub.docker.com > depot > Settings > Make private" -ForegroundColor DarkGray
Write-Host ""
Write-Host "Etape suivante - secret de tirage puis deploiement :" -ForegroundColor Cyan
Write-Host "  .\scripts\create-pull-secret.ps1 -Registry $prefix -Username <votre-compte>"
Write-Host "  helm upgrade --install dotnetgigs charts/dotnetgigs -n dotnetgigs --create-namespace ``"
Write-Host "    -f charts/dotnetgigs/values-aks.yaml --set global.imageRegistry=$prefix"
Write-Host ""
