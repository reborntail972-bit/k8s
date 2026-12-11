<#
.SYNOPSIS
    Deploie la supervision (Prometheus + Grafana) et la journalisation
    centralisee (EFK).

.DESCRIPTION
    Installe en une commande les deux piles exigees par l'enonce :

      namespace monitoring
        - Prometheus          : collecte et stockage des metriques
        - kube-state-metrics  : metriques d'ETAT des objets Kubernetes
        - node-exporter       : metriques de RESSOURCES des noeuds
        - Grafana             : tableau de bord de synthese (facade de lecture
                                de Prometheus, provisionnee depuis le depot)

      namespace logging
        - Elasticsearch       : stockage et indexation des logs
        - Kibana              : tableaux de bord et recherche
        - Fluent Bit          : collecte sur chaque noeud (DaemonSet)

    Les versions des charts sont epinglees pour que le deploiement soit
    reproductible a l'identique sur chaque poste et le jour de la soutenance.

    L'ordre d'installation compte :
      - Grafana est installe APRES Prometheus, dont il est la source de donnees ;
      - Elasticsearch doit etre pret avant Kibana (qui refuse de demarrer sans
        lui) et avant Fluent Bit (qui accumulerait sinon des erreurs d'envoi).

.PARAMETER Context
    Contexte kubectl cible. Defaut : le contexte courant.

.PARAMETER SkipLogging
    N'installe que la supervision. Utile sur une machine a memoire limitee : la
    pile EFK demande environ 3 Go a elle seule.

.PARAMETER SkipMonitoring
    N'installe que la pile de logs (implique -SkipGrafana).

.PARAMETER SkipGrafana
    Installe Prometheus sans Grafana. L'exigence de l'enonce ("donnees
    affichees dans un Prometheus") reste satisfaite ; cela economise environ
    446 Mio sur un cluster local contraint (valeur mesuree par "kubectl top pod",
    Prometheus n'en utilisant que 260 Mio).

.EXAMPLE
    .\scripts\deploy-observability.ps1 -Context kind-dotnetgigs

.EXAMPLE
    .\scripts\deploy-observability.ps1 -Context kind-dotnetgigs -SkipLogging

.EXAMPLE
    .\scripts\deploy-observability.ps1 -Context kind-dotnetgigs -SkipGrafana
#>
[CmdletBinding()]
param(
    [string]$Context = "",
    [switch]$SkipLogging,
    [switch]$SkipMonitoring,
    [switch]$SkipGrafana
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot

$k = @()
$h = @()
if ($Context) {
    $k += @("--context", $Context)
    $h += @("--kube-context", $Context)
}

# Versions epinglees.
$PROMETHEUS_CHART = "31.1.0"
$ELASTIC_CHART = "7.17.3"
$FLUENTBIT_CHART = "0.59.0"
# Chart Grafana : attention au depot. Le chart historique "grafana/grafana" est
# marque DEPRECATED depuis sa version 10.5.x ; le chart maintenu est publie par
# la communaute sur grafana-community.github.io.
$GRAFANA_CHART = "15.0.0"

function Wait-Pods {
    param([string]$Namespace, [string]$Selector, [int]$TimeoutSeconds = 600)
    Write-Host "    attente des pods ($Selector)..." -ForegroundColor DarkGray
    kubectl @k -n $Namespace wait --for=condition=Ready pod -l $Selector --timeout="${TimeoutSeconds}s"
    if ($LASTEXITCODE -ne 0) { throw "Les pods '$Selector' du namespace $Namespace ne sont pas devenus Ready" }
}

Write-Host ""
Write-Host "Deploiement de la supervision et de la journalisation" -ForegroundColor Cyan
Write-Host ""

# ------------------------------------------------------------- depots Helm ---
Write-Host "Ajout des depots Helm..." -ForegroundColor Yellow
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts 2>&1 | Out-Null
helm repo add grafana-community https://grafana-community.github.io/helm-charts 2>&1 | Out-Null
helm repo add elastic https://helm.elastic.co 2>&1 | Out-Null
helm repo add fluent https://fluent.github.io/helm-charts 2>&1 | Out-Null
helm repo update 2>&1 | Out-Null
Write-Host "  depots a jour" -ForegroundColor DarkGray

# ------------------------------------------------------------- Prometheus ----
if (-not $SkipMonitoring) {
    Write-Host ""
    Write-Host "[1/3] Prometheus (namespace monitoring)" -ForegroundColor Yellow

    helm @h upgrade --install prometheus prometheus-community/prometheus `
        --version $PROMETHEUS_CHART `
        --namespace monitoring --create-namespace `
        -f (Join-Path $RepoRoot "infra\monitoring\prometheus-values.yaml") `
        --timeout 10m
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation de Prometheus" }

    Wait-Pods -Namespace "monitoring" -Selector "app.kubernetes.io/name=prometheus" -TimeoutSeconds 420
    Write-Host "  Prometheus operationnel" -ForegroundColor Green
} else {
    Write-Host "[1/3] Prometheus : ignore (-SkipMonitoring)" -ForegroundColor DarkGray
}

# ---------------------------------------------------------------- Grafana ----
if ((-not $SkipMonitoring) -and (-not $SkipGrafana)) {
    Write-Host ""
    Write-Host "[2/3] Grafana (namespace monitoring)" -ForegroundColor Yellow

    # Le namespace existe deja si Prometheus vient d'etre installe ; cette
    # creation idempotente permet de relancer l'etape seule.
    kubectl @k create namespace monitoring --dry-run=client -o yaml | kubectl @k apply -f - | Out-Null

    # Le tableau de bord est versionne dans le depot, puis transforme en
    # ConfigMap. Le conteneur annexe de Grafana surveille les ConfigMap portant
    # l'etiquette grafana_dashboard=1 et les charge sans redemarrage.
    # La cle "dotnetgigs.json" doit correspondre au chemin declare dans
    # grafana-values.yaml (default_home_dashboard_path).
    $dashboard = Join-Path $RepoRoot "infra\monitoring\grafana-dashboard-dotnetgigs.json"
    if (-not (Test-Path $dashboard)) { throw "Tableau de bord introuvable : $dashboard" }

    Write-Host "  tableau de bord -> ConfigMap..." -ForegroundColor DarkGray
    kubectl @k -n monitoring create configmap grafana-dashboard-dotnetgigs `
        --from-file=dotnetgigs.json=$dashboard `
        --dry-run=client -o yaml | kubectl @k apply -f - | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Echec de la creation de la ConfigMap du tableau de bord" }

    kubectl @k -n monitoring label configmap grafana-dashboard-dotnetgigs grafana_dashboard=1 --overwrite | Out-Null

    helm @h upgrade --install grafana grafana-community/grafana `
        --version $GRAFANA_CHART `
        --namespace monitoring `
        -f (Join-Path $RepoRoot "infra\monitoring\grafana-values.yaml") `
        --timeout 10m
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation de Grafana" }

    Wait-Pods -Namespace "monitoring" -Selector "app.kubernetes.io/name=grafana" -TimeoutSeconds 420
    Write-Host "  Grafana operationnel" -ForegroundColor Green
} else {
    $raison = if ($SkipMonitoring) { "-SkipMonitoring" } else { "-SkipGrafana" }
    Write-Host "[2/3] Grafana : ignore ($raison)" -ForegroundColor DarkGray
}

# -------------------------------------------------------------------- EFK ----
if (-not $SkipLogging) {
    Write-Host ""
    Write-Host "[3/3] Pile de logs EFK (namespace logging)" -ForegroundColor Yellow

    # --- Elasticsearch -------------------------------------------------------
    Write-Host "  Elasticsearch..." -ForegroundColor Yellow
    helm @h upgrade --install elasticsearch elastic/elasticsearch `
        --version $ELASTIC_CHART `
        --namespace logging --create-namespace `
        -f (Join-Path $RepoRoot "infra\logging\elasticsearch-values.yaml") `
        --timeout 12m
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation d'Elasticsearch" }

    # Elasticsearch doit etre pret AVANT Kibana et Fluent Bit.
    Wait-Pods -Namespace "logging" -Selector "app=dotnetgigs-logs-master" -TimeoutSeconds 600

    # Statut "yellow" attendu avec un noeud unique : les replicas de shards ne
    # peuvent pas etre alloues faute d'un second noeud. Ce n'est pas une erreur.
    $health = kubectl @k -n logging exec dotnetgigs-logs-master-0 -c elasticsearch -- `
        curl -s "http://localhost:9200/_cluster/health" 2>$null
    if ($health -match '"status":"(green|yellow)"') {
        Write-Host "    cluster Elasticsearch : $($matches[1])" -ForegroundColor Green
    } else {
        Write-Host "    ATTENTION : statut du cluster Elasticsearch indetermine" -ForegroundColor Yellow
    }

    # --- Kibana --------------------------------------------------------------
    Write-Host "  Kibana..." -ForegroundColor Yellow
    helm @h upgrade --install kibana elastic/kibana `
        --version $ELASTIC_CHART `
        --namespace logging `
        -f (Join-Path $RepoRoot "infra\logging\kibana-values.yaml") `
        --timeout 12m
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation de Kibana" }

    # --- Fluent Bit ----------------------------------------------------------
    Write-Host "  Fluent Bit..." -ForegroundColor Yellow
    helm @h upgrade --install fluent-bit fluent/fluent-bit `
        --version $FLUENTBIT_CHART `
        --namespace logging `
        -f (Join-Path $RepoRoot "infra\logging\fluent-bit-values.yaml") `
        --timeout 10m
    if ($LASTEXITCODE -ne 0) { throw "Echec de l'installation de Fluent Bit" }

    Wait-Pods -Namespace "logging" -Selector "app.kubernetes.io/name=fluent-bit" -TimeoutSeconds 300
    Wait-Pods -Namespace "logging" -Selector "app=kibana" -TimeoutSeconds 600
    Write-Host "  Pile de logs operationnelle" -ForegroundColor Green
} else {
    Write-Host ""
    Write-Host "[3/3] Pile de logs : ignoree (-SkipLogging)" -ForegroundColor DarkGray
}

# ------------------------------------------------------------------ bilan ----
Write-Host ""
Write-Host "Termine." -ForegroundColor Green
Write-Host ""
Write-Host "Acces aux interfaces :" -ForegroundColor Cyan
if (-not $SkipMonitoring) {
    Write-Host "  Prometheus :  kubectl -n monitoring port-forward svc/prometheus-server 9090:80"
    Write-Host "                puis http://localhost:9090  (Status > Targets)"
    if (-not $SkipGrafana) {
        Write-Host "  Grafana    :  kubectl -n monitoring port-forward svc/grafana 3000:80"
        Write-Host "                puis http://localhost:3000  (admin / dotnetgigs)"
        Write-Host "                tableau de bord 'DotNetGigs - Etat de la plateforme'"
    }
}
if (-not $SkipLogging) {
    Write-Host "  Kibana     :  kubectl -n logging port-forward svc/kibana-kibana 5601:5601"
    Write-Host "                puis http://localhost:5601/app/dashboards"
    Write-Host ""
    Write-Host "Creation des tableaux de bord Kibana :" -ForegroundColor Cyan
    Write-Host "  .\scripts\setup-kibana-dashboards.ps1$(if ($Context) { " -Context $Context" })"
    Write-Host "  (ou -ImportOnly pour importer ceux deja versionnes dans le depot)"
}
Write-Host ""
