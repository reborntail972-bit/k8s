<#
.SYNOPSIS
    Cree dans Kibana la vue de donnees, les recherches sauvegardees et le
    tableau de bord des logs, puis les exporte dans le depot.

.DESCRIPTION
    Repond aux deux exigences de l'enonce sur l'exploitation des logs :

      - "un dashboard montrant les logs d'un service donne sur une periode"
            -> tableau de bord "DotNetGigs - Logs applicatifs", compose de la
               repartition par niveau, de la repartition par service et du flux
               de logs filtrable. La periode se choisit avec le selecteur de
               temps de Kibana.

      - "un filtre/recherche permettant de retrouver les erreurs d'un service
         (level=ERROR, HTTP 5xx...)"
            -> recherche sauvegardee "Erreurs applicatives (level=ERROR)",
               qui s'appuie sur le champ "level" produit par Fluent Bit a
               partir des prefixes de niveau d'ASP.NET Core.

    Les objets sont crees via l'API des objets sauvegardes de Kibana, puis
    EXPORTES vers infra/logging/kibana-saved-objects.ndjson. Le fichier exporte
    est versionne dans le depot : un nouveau cluster peut donc recevoir les
    memes tableaux de bord sans rejouer ce script, par un simple import
    (voir -ImportOnly ou l'interface de Kibana).

    Le script est idempotent : il peut etre relance sans creer de doublons
    (overwrite=true).

.PARAMETER Context
    Contexte kubectl. Defaut : le contexte courant.

.PARAMETER Namespace
    Namespace de la pile de logs. Defaut : logging

.PARAMETER LocalPort
    Port local pour la redirection vers Kibana. Defaut : 5601

.PARAMETER ImportOnly
    N'effectue que l'import du fichier NDJSON existant, sans recreer les
    objets. C'est ce qu'il faut utiliser pour reconstituer les tableaux de bord
    sur un cluster vierge.

.EXAMPLE
    .\scripts\setup-kibana-dashboards.ps1 -Context kind-dotnetgigs

.EXAMPLE
    .\scripts\setup-kibana-dashboards.ps1 -Context mon-aks -ImportOnly
#>
[CmdletBinding()]
param(
    [string]$Context = "",
    [string]$Namespace = "logging",
    [int]$LocalPort = 5601,
    [switch]$ImportOnly
)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
$ExportPath = Join-Path $RepoRoot "infra\logging\kibana-saved-objects.ndjson"

$k = @()
if ($Context) { $k += @("--context", $Context) }

$base = "http://localhost:$LocalPort"

# Identifiants fixes des objets : ils rendent le script idempotent et
# permettent au tableau de bord de referencer les autres objets de maniere
# stable.
$IDX_ID = "dotnetgigs-logs-view"
$SEARCH_ALL_ID = "dotnetgigs-search-all"
$SEARCH_ERR_ID = "dotnetgigs-search-errors"
$VIS_LEVELS_ID = "dotnetgigs-vis-levels"
$VIS_SERVICES_ID = "dotnetgigs-vis-services"
$DASHBOARD_ID = "dotnetgigs-dashboard-logs"

# ---------------------------------------------------------------------------
#  Redirection de port vers Kibana
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host "Ouverture d'une redirection de port vers Kibana..." -ForegroundColor Cyan

$pfArgs = $k + @("-n", $Namespace, "port-forward", "svc/kibana-kibana", "${LocalPort}:5601")
$pf = Start-Process -FilePath "kubectl" -ArgumentList $pfArgs -PassThru -WindowStyle Hidden

try {
    # Kibana met une a trois minutes a devenir reellement interrogeable apres
    # le demarrage du pod (optimisation des bundles, migration des index
    # systeme). On attend son statut "available" plutot qu'un simple port
    # ouvert.
    Write-Host "  attente de la disponibilite de l'API Kibana..." -ForegroundColor DarkGray
    $ready = $false
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 5
        try {
            $st = Invoke-RestMethod -Uri "$base/api/status" -TimeoutSec 10
            if ($st.status.overall.state -eq "green" -or $st.status.overall.level -eq "available") {
                $ready = $true
                break
            }
        } catch {
            # Port-forward pas encore etabli, ou Kibana encore en demarrage.
        }
    }
    if (-not $ready) { throw "Kibana n'est pas devenu disponible sur $base" }
    Write-Host "  Kibana disponible" -ForegroundColor Green

    # L'en-tete kbn-xsrf est OBLIGATOIRE sur toutes les requetes d'ecriture de
    # l'API Kibana. Sans lui, la reponse est 400 "Request must contain a
    # kbn-xsrf header".
    $headers = @{ "kbn-xsrf" = "true"; "Content-Type" = "application/json" }

    # -----------------------------------------------------------------------
    #  Mode import seul
    # -----------------------------------------------------------------------
    if ($ImportOnly) {
        if (-not (Test-Path $ExportPath)) {
            throw "Fichier d'objets sauvegardes introuvable : $ExportPath"
        }
        Write-Host ""
        Write-Host "Import de $ExportPath" -ForegroundColor Cyan

        # L'API d'import attend un envoi multipart. curl.exe le gere de maniere
        # fiable, contrairement a Invoke-RestMethod sur Windows PowerShell 5.1.
        $res = curl.exe -s -X POST "$base/api/saved_objects/_import?overwrite=true" `
            -H "kbn-xsrf: true" `
            -F "file=@$ExportPath"
        Write-Host $res
        Write-Host ""
        Write-Host "Import termine." -ForegroundColor Green
        return
    }

    # -----------------------------------------------------------------------
    #  1. Vue de donnees (index pattern)
    # -----------------------------------------------------------------------
    Write-Host ""
    Write-Host "[1/5] Vue de donnees 'dotnetgigs-*'" -ForegroundColor Yellow

    # timeFieldName est indispensable : sans champ temporel, Kibana ne propose
    # ni selecteur de periode ni histogramme, et l'exigence "sur une periode"
    # ne peut pas etre satisfaite.
    $idxBody = @{
        attributes = @{
            title         = "dotnetgigs-*"
            timeFieldName = "@timestamp"
        }
    } | ConvertTo-Json -Depth 10

    Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/index-pattern/$IDX_ID`?overwrite=true" `
        -Headers $headers -Body $idxBody | Out-Null
    Write-Host "      cree" -ForegroundColor DarkGray

    # Reference partagee par tous les objets qui interrogent cette vue.
    $idxRef = @(@{
            id   = $IDX_ID
            name = "kibanaSavedObjectMeta.searchSourceJSON.index"
            type = "index-pattern"
        })

    # -----------------------------------------------------------------------
    #  2. Recherche sauvegardee : tous les logs applicatifs
    # -----------------------------------------------------------------------
    Write-Host "[2/5] Recherche 'Logs applicatifs - tous services'" -ForegroundColor Yellow

    # searchSourceJSON est une CHAINE contenant du JSON, et non un objet : c'est
    # le format impose par Kibana. D'ou la double serialisation.
    $srcAll = @{
        query        = @{ query = 'kubernetes.namespace_name : "dotnetgigs"'; language = "kuery" }
        filter       = @()
        indexRefName = "kibanaSavedObjectMeta.searchSourceJSON.index"
    } | ConvertTo-Json -Depth 10 -Compress

    $searchAllBody = @{
        attributes = @{
            title                   = "DotNetGigs - Logs applicatifs (tous services)"
            description             = "Flux des logs du namespace dotnetgigs. Filtrer sur la colonne 'composant' pour cibler un service."
            columns                 = @("kubernetes.labels.app_kubernetes_io/component", "level", "log")
            sort                    = @(, @("@timestamp", "desc"))
            kibanaSavedObjectMeta   = @{ searchSourceJSON = $srcAll }
        }
        references = $idxRef
    } | ConvertTo-Json -Depth 10

    Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/search/$SEARCH_ALL_ID`?overwrite=true" `
        -Headers $headers -Body $searchAllBody | Out-Null
    Write-Host "      cree" -ForegroundColor DarkGray

    # -----------------------------------------------------------------------
    #  3. Recherche sauvegardee : les erreurs
    # -----------------------------------------------------------------------
    Write-Host "[3/5] Recherche 'Erreurs applicatives (level=ERROR)'" -ForegroundColor Yellow

    # Le champ "level" est produit par Fluent Bit a partir du prefixe de niveau
    # d'ASP.NET Core (fail -> ERROR, crit -> CRITICAL). On y ajoute la
    # detection des reponses HTTP 5xx, qu'ASP.NET Core journalise dans la ligne
    # "Request finished in ... 500 ...".
    $srcErr = @{
        query        = @{
            query    = 'kubernetes.namespace_name : "dotnetgigs" and (level : ("ERROR" or "CRITICAL") or log : ("*500*" or "*502*" or "*503*"))'
            language = "kuery"
        }
        filter       = @()
        indexRefName = "kibanaSavedObjectMeta.searchSourceJSON.index"
    } | ConvertTo-Json -Depth 10 -Compress

    $searchErrBody = @{
        attributes = @{
            title                 = "DotNetGigs - Erreurs applicatives (level=ERROR / HTTP 5xx)"
            description           = "Erreurs des microservices : niveau ERROR ou CRITICAL, et reponses HTTP 5xx."
            columns               = @("kubernetes.labels.app_kubernetes_io/component", "level", "logger", "log")
            sort                  = @(, @("@timestamp", "desc"))
            kibanaSavedObjectMeta = @{ searchSourceJSON = $srcErr }
        }
        references = $idxRef
    } | ConvertTo-Json -Depth 10

    Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/search/$SEARCH_ERR_ID`?overwrite=true" `
        -Headers $headers -Body $searchErrBody | Out-Null
    Write-Host "      cree" -ForegroundColor DarkGray

    # -----------------------------------------------------------------------
    #  4. Visualisations
    # -----------------------------------------------------------------------
    Write-Host "[4/5] Visualisations (niveaux, services)" -ForegroundColor Yellow

    # Les agregations portent sur les sous-champs .keyword : les champs texte
    # sont analyses et ne peuvent pas servir de cle d'agregation.
    $visLevels = @{
        title  = "Repartition par niveau de log"
        type   = "pie"
        aggs   = @(
            @{ id = "1"; enabled = $true; type = "count"; schema = "metric"; params = @{} },
            @{ id = "2"; enabled = $true; type = "terms"; schema = "segment"; params = @{
                    field = "level.keyword"; orderBy = "1"; order = "desc"; size = 10
                    otherBucket = $false; missingBucket = $false
                }
            }
        )
        params = @{ type = "pie"; addTooltip = $true; addLegend = $true; legendPosition = "right"; isDonut = $true }
    } | ConvertTo-Json -Depth 20 -Compress

    $visLevelsBody = @{
        attributes = @{
            title                 = "DotNetGigs - Repartition par niveau de log"
            visState              = $visLevels
            uiStateJSON           = "{}"
            description           = "Proportion de logs INFO / WARNING / ERROR / CRITICAL."
            kibanaSavedObjectMeta = @{ searchSourceJSON = $srcAll }
        }
        references = $idxRef
    } | ConvertTo-Json -Depth 20

    Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/visualization/$VIS_LEVELS_ID`?overwrite=true" `
        -Headers $headers -Body $visLevelsBody | Out-Null

    # Histogramme temporel reparti par service : c'est le coeur de l'exigence
    # "les logs d'un service donne sur une periode".
    $visServices = @{
        title  = "Volume de logs par service"
        type   = "histogram"
        aggs   = @(
            @{ id = "1"; enabled = $true; type = "count"; schema = "metric"; params = @{} },
            @{ id = "2"; enabled = $true; type = "date_histogram"; schema = "segment"; params = @{
                    field = "@timestamp"; interval = "auto"; min_doc_count = 1
                    useNormalizedEsInterval = $true; drop_partials = $false
                }
            },
            @{ id = "3"; enabled = $true; type = "terms"; schema = "group"; params = @{
                    field = "kubernetes.labels.app_kubernetes_io/component.keyword"
                    orderBy = "1"; order = "desc"; size = 10
                    otherBucket = $false; missingBucket = $false
                }
            }
        )
        params = @{ type = "histogram"; addTooltip = $true; addLegend = $true; legendPosition = "right" }
    } | ConvertTo-Json -Depth 20 -Compress

    $visServicesBody = @{
        attributes = @{
            title                 = "DotNetGigs - Volume de logs par service"
            visState              = $visServices
            uiStateJSON           = "{}"
            description           = "Nombre de lignes de log par service au fil du temps."
            kibanaSavedObjectMeta = @{ searchSourceJSON = $srcAll }
        }
        references = $idxRef
    } | ConvertTo-Json -Depth 20

    Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/visualization/$VIS_SERVICES_ID`?overwrite=true" `
        -Headers $headers -Body $visServicesBody | Out-Null
    Write-Host "      creees" -ForegroundColor DarkGray

    # -----------------------------------------------------------------------
    #  5. Tableau de bord
    # -----------------------------------------------------------------------
    Write-Host "[5/5] Tableau de bord 'DotNetGigs - Logs applicatifs'" -ForegroundColor Yellow

    # Les panneaux referencent les objets par panelRefName, resolu grace au
    # tableau references ci-dessous. La grille fait 48 colonnes de large.
    $panels = @(
        @{ panelIndex = "1"; gridData = @{ x = 0; y = 0; w = 24; h = 12; i = "1" }; panelRefName = "panel_0"; embeddableConfig = @{} }
        @{ panelIndex = "2"; gridData = @{ x = 24; y = 0; w = 24; h = 12; i = "2" }; panelRefName = "panel_1"; embeddableConfig = @{} }
        @{ panelIndex = "3"; gridData = @{ x = 0; y = 12; w = 48; h = 15; i = "3" }; panelRefName = "panel_2"; embeddableConfig = @{} }
        @{ panelIndex = "4"; gridData = @{ x = 0; y = 27; w = 48; h = 15; i = "4" }; panelRefName = "panel_3"; embeddableConfig = @{} }
    ) | ConvertTo-Json -Depth 20 -Compress

    $dashBody = @{
        attributes = @{
            title                 = "DotNetGigs - Logs applicatifs"
            description           = "Supervision des logs des microservices : volume par service, repartition par niveau, flux complet et erreurs. La periode se regle avec le selecteur de temps."
            panelsJSON            = $panels
            optionsJSON           = '{"hidePanelTitles":false,"useMargins":true}'
            version               = 1
            timeRestore           = $true
            timeFrom              = "now-24h"
            timeTo                = "now"
            refreshInterval       = @{ pause = $false; value = 30000 }
            kibanaSavedObjectMeta = @{ searchSourceJSON = '{"query":{"query":"","language":"kuery"},"filter":[]}' }
        }
        references = @(
            @{ name = "panel_0"; type = "visualization"; id = $VIS_SERVICES_ID }
            @{ name = "panel_1"; type = "visualization"; id = $VIS_LEVELS_ID }
            @{ name = "panel_2"; type = "search"; id = $SEARCH_ERR_ID }
            @{ name = "panel_3"; type = "search"; id = $SEARCH_ALL_ID }
        )
    } | ConvertTo-Json -Depth 20

    Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/dashboard/$DASHBOARD_ID`?overwrite=true" `
        -Headers $headers -Body $dashBody | Out-Null
    Write-Host "      cree" -ForegroundColor DarkGray

    # -----------------------------------------------------------------------
    #  Export vers le depot
    # -----------------------------------------------------------------------
    Write-Host ""
    Write-Host "Export des objets vers le depot..." -ForegroundColor Cyan

    $exportBody = @{
        objects               = @(
            @{ type = "dashboard"; id = $DASHBOARD_ID }
        )
        includeReferencesDeep = $true
    } | ConvertTo-Json -Depth 10

    $ndjson = Invoke-RestMethod -Method POST -Uri "$base/api/saved_objects/_export" `
        -Headers $headers -Body $exportBody

    # La reponse est du NDJSON brut : on l'ecrit tel quel, sans BOM, pour que
    # l'API d'import de Kibana puisse le relire.
    $text = if ($ndjson -is [string]) { $ndjson } else { ($ndjson | Out-String) }
    [System.IO.File]::WriteAllText($ExportPath, $text, (New-Object System.Text.UTF8Encoding $false))

    $lines = ($text -split "`n" | Where-Object { $_.Trim() }).Count
    Write-Host "  $lines objets exportes vers $ExportPath" -ForegroundColor Green

    Write-Host ""
    Write-Host "Termine. Acces a Kibana :" -ForegroundColor Green
    Write-Host "  kubectl -n $Namespace port-forward svc/kibana-kibana 5601:5601" -ForegroundColor DarkGray
    Write-Host "  puis http://localhost:5601/app/dashboards" -ForegroundColor DarkGray
    Write-Host ""
}
finally {
    if ($pf -and -not $pf.HasExited) {
        Stop-Process -Id $pf.Id -Force -ErrorAction SilentlyContinue
        Write-Host "Redirection de port fermee." -ForegroundColor DarkGray
    }
}
