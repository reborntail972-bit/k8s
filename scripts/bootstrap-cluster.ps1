<#
.SYNOPSIS
    Prepare un cluster vierge : CNI, ingress controller et metrics-server.

.DESCRIPTION
    Installe les PREREQUIS du cluster, c'est-a-dire tout ce que le chart Helm ne
    doit PAS contenir (l'enonce exige explicitement que le paquet Helm ne
    comporte pas de controleur d'ingress).

    Composants installes :

      1. Calico (cluster kind uniquement)
         Le cluster kind du projet est cree avec disableDefaultCNI, car kindnet,
         le CNI par defaut, n'implemente pas les NetworkPolicy : il les accepte
         sans jamais les appliquer. Sans Calico, le cloisonnement reseau du
         chart serait une illusion.
         Sur AKS, le CNI est fourni par Azure : cette etape est ignoree.

      2. ingress-nginx
         Controleur d'ingress. La variante "kind" du manifeste officiel publie
         le controleur en hostPort sur le noeud portant l'etiquette
         ingress-ready, ce qui le rend joignable via les extraPortMappings du
         cluster. Sur AKS, c'est la variante "cloud" qui cree un vrai
         LoadBalancer Azure.

      3. metrics-server
         Fournit les metriques CPU/memoire des pods, indispensables au HPA et a
         "kubectl top". Sur kind, le patch --kubelet-insecure-tls est
         obligatoire (certificats kubelet auto-signes par noeud).
         AKS fournit deja metrics-server : cette etape est ignoree.

.PARAMETER Context
    Contexte kubectl cible. Defaut : le contexte courant.

.PARAMETER Target
    "kind" (defaut) ou "aks". Determine les variantes de manifestes installees.

.EXAMPLE
    .\scripts\bootstrap-cluster.ps1 -Context kind-dotnetgigs -Target kind

.EXAMPLE
    .\scripts\bootstrap-cluster.ps1 -Context mon-aks -Target aks
#>
[CmdletBinding()]
param(
    [string]$Context = "",
    [ValidateSet("kind", "aks")]
    [string]$Target = "kind"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot

$k = @()
if ($Context) { $k += @("--context", $Context) }

# Versions epinglees : un bootstrap doit etre reproductible a l'identique sur
# le poste de chaque membre du groupe et le jour de la soutenance.
$CALICO_VERSION = "v3.29.1"
$INGRESS_NGINX_VERSION = "controller-v1.12.1"
$METRICS_SERVER_VERSION = "v0.7.2"

function Wait-Rollout {
    param([string]$Namespace, [string]$Resource, [int]$TimeoutSeconds = 300)
    Write-Host "    attente de $Resource ..." -ForegroundColor DarkGray
    kubectl @k -n $Namespace rollout status $Resource --timeout="${TimeoutSeconds}s"
    if ($LASTEXITCODE -ne 0) { throw "$Resource n'est pas devenu disponible dans le delai imparti" }
}

Write-Host ""
Write-Host "Preparation du cluster (cible : $Target)" -ForegroundColor Cyan
kubectl @k cluster-info | Select-Object -First 1
Write-Host ""

# --------------------------------------------------------------- 1. Calico ---
if ($Target -eq "kind") {
    Write-Host "[1/3] Calico $CALICO_VERSION (CNI + NetworkPolicy)" -ForegroundColor Yellow
    kubectl @k apply -f "https://raw.githubusercontent.com/projectcalico/calico/$CALICO_VERSION/manifests/calico.yaml" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation de Calico" }

    Write-Host "    attente des noeuds Ready (les noeuds restent NotReady sans CNI)" -ForegroundColor DarkGray
    kubectl @k wait --for=condition=Ready nodes --all --timeout=300s | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Les noeuds ne sont pas passes Ready" }
    Write-Host "    Calico operationnel" -ForegroundColor Green
} else {
    Write-Host "[1/3] Calico : ignore (le CNI est fourni par AKS)" -ForegroundColor DarkGray
    Write-Host "      Verifiez que le cluster AKS applique bien les NetworkPolicy :" -ForegroundColor DarkGray
    Write-Host "      az aks create ... --network-policy calico   (ou cilium)" -ForegroundColor DarkGray
}

# -------------------------------------------------------- 2. ingress-nginx ---
Write-Host ""
Write-Host "[2/3] ingress-nginx $INGRESS_NGINX_VERSION" -ForegroundColor Yellow
$provider = if ($Target -eq "kind") { "kind" } else { "cloud" }
kubectl @k apply -f "https://raw.githubusercontent.com/kubernetes/ingress-nginx/$INGRESS_NGINX_VERSION/deploy/static/provider/$provider/deploy.yaml" | Out-Null
if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation d'ingress-nginx" }
Wait-Rollout -Namespace "ingress-nginx" -Resource "deployment/ingress-nginx-controller"
Write-Host "    ingress controller operationnel" -ForegroundColor Green

if ($Target -eq "aks") {
    Write-Host ""
    Write-Host "    IP publique attribuee par Azure (peut prendre 1 a 2 minutes) :" -ForegroundColor DarkGray
    kubectl @k -n ingress-nginx get svc ingress-nginx-controller
    Write-Host "    Reportez cette IP dans ingress.host (ex. dotnetgigs.<IP>.nip.io)" -ForegroundColor DarkGray
}

# ------------------------------------------------------- 3. metrics-server ---
Write-Host ""
if ($Target -eq "kind") {
    Write-Host "[3/3] metrics-server $METRICS_SERVER_VERSION" -ForegroundColor Yellow
    kubectl @k apply -f "https://github.com/kubernetes-sigs/metrics-server/releases/download/$METRICS_SERVER_VERSION/components.yaml" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation de metrics-server" }

    # Sans ce patch, metrics-server ne devient jamais Ready sur kind et le HPA
    # affiche <unknown> indefiniment.
    $patchFile = Join-Path $RepoRoot "infra\bootstrap\metrics-server-kind-patch.yaml"
    Write-Host "    application du patch --kubelet-insecure-tls (specifique kind)" -ForegroundColor DarkGray
    kubectl @k -n kube-system patch deployment metrics-server --patch-file $patchFile | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Echec du patch de metrics-server" }

    Wait-Rollout -Namespace "kube-system" -Resource "deployment/metrics-server"

    Write-Host "    verification de la remontee des metriques" -ForegroundColor DarkGray
    $ok = $false
    for ($i = 0; $i -lt 12; $i++) {
        Start-Sleep -Seconds 10
        kubectl @k top nodes 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $ok = $true; break }
    }
    if (-not $ok) { throw "metrics-server ne renvoie pas de metriques (kubectl top nodes echoue)" }
    Write-Host "    metriques disponibles" -ForegroundColor Green
} else {
    Write-Host "[3/3] metrics-server : ignore (deja installe et configure par AKS)" -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "Cluster pret." -ForegroundColor Green
Write-Host ""
Write-Host "Etapes suivantes :" -ForegroundColor Cyan
Write-Host "  .\scripts\generate-tls-cert.ps1$(if ($Context) { " -Context $Context" })"
if ($Target -eq "kind") {
    Write-Host "  .\scripts\build-images.ps1"
    Write-Host "  .\scripts\load-images-kind.ps1"
}
Write-Host "  helm upgrade --install dotnetgigs charts/dotnetgigs -n dotnetgigs --create-namespace -f charts/dotnetgigs/values-$Target.yaml"
Write-Host ""
