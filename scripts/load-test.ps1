<#
.SYNOPSIS
    Genere de la charge sur l'application pour demontrer le declenchement du HPA.

.DESCRIPTION
    Exigence de l'enonce : "Demontrer (meme de maniere simple avec un outil de
    charge) que les replicas augmentent lorsque la charge augmente".

    La charge est generee par plusieurs pods "hey" lances DANS le cluster, et
    non depuis la machine hote. Deux raisons :

      1. Le trafic emis depuis Windows traverserait la redirection de port de
         kind, qui plafonne le debit et faussait la mesure.
      2. Le trafic interne au cluster vise directement le Service "web", donc
         sans passer par le dechiffrement TLS de l'ingress, ce qui concentre la
         consommation CPU sur les applications plutot que sur nginx.

    Les requetes ciblent la page d'accueil de web, qui appelle jobs-api a chaque
    affichage : la charge se propage donc jusqu'a l'API surveillee par le HPA.

    Pendant le test, observer dans un autre terminal :
        kubectl -n dotnetgigs get hpa -w
        kubectl -n dotnetgigs get pods -w

.PARAMETER Namespace
    Namespace de l'application. Defaut : dotnetgigs

.PARAMETER Context
    Contexte kubectl. Defaut : le contexte courant.

.PARAMETER Workers
    Nombre de pods generateurs de charge. Defaut : 3

.PARAMETER Duration
    Duree de la charge. Defaut : 300s (5 min, de quoi laisser le HPA reagir).

.PARAMETER Concurrency
    Requetes simultanees par pod generateur. Defaut : 50

.EXAMPLE
    .\scripts\load-test.ps1 -Context kind-dotnetgigs

.EXAMPLE
    .\scripts\load-test.ps1 -Context kind-dotnetgigs -Workers 5 -Duration 600s
#>
[CmdletBinding()]
param(
    [string]$Namespace = "dotnetgigs",
    [string]$Context = "",
    [int]$Workers = 3,
    [string]$Duration = "300s",
    [int]$Concurrency = 50,
    [switch]$Cleanup
)

$ErrorActionPreference = "Stop"

$kubectlArgs = @()
if ($Context) { $kubectlArgs += @("--context", $Context) }

$labelSelector = "app=dotnetgigs-loadtest"

# ---------------------------------------------------------------- nettoyage --
if ($Cleanup) {
    Write-Host "Suppression des generateurs de charge..." -ForegroundColor Cyan
    kubectl @kubectlArgs -n $Namespace delete pod -l $labelSelector --ignore-not-found
    Write-Host "Termine." -ForegroundColor Green
    return
}

# La charge passe par le Service de l'ingress controller, et non directement
# par le Service "web".
#
# C'est impose par le cloisonnement reseau : la NetworkPolicy
# "web-allow-ingress-controller" n'autorise les connexions vers web QUE depuis
# le namespace ingress-nginx. Un pod generateur place dans le namespace de
# l'application verrait donc ses paquets droppes s'il visait web en direct.
#
# Passer par l'ingress controller est aussi plus representatif : c'est le
# chemin reel du trafic utilisateur. L'en-tete Host est obligatoire, l'ingress
# routant par nom d'hote.
#
# La cible est en HTTPS, et ce n'est pas un detail : l'annotation
# force-ssl-redirect de l'Ingress fait repondre 308 a toute requete HTTP, SANS
# jamais contacter le backend. Une charge envoyee en http:// consomme donc du
# CPU dans le generateur et dans nginx, mais laisse web et jobs-api a 0 % : le
# HPA ne bouge jamais. C'est une erreur facile a ne pas voir.
#
# hey accepte le certificat auto-signe : son transport HTTP est configure avec
# InsecureSkipVerify.
$target = "https://ingress-nginx-controller.ingress-nginx.svc.cluster.local/"

Write-Host ""
Write-Host "Test de charge" -ForegroundColor Cyan
Write-Host "  cible       : $target (via l'ingress controller, seul autorise a joindre web)"
Write-Host "  generateurs : $Workers pod(s)"
Write-Host "  duree       : $Duration"
Write-Host "  parallelisme: $Concurrency requetes simultanees par pod"
Write-Host ""

# Etat de depart, pour comparaison.
Write-Host "Etat AVANT la charge :" -ForegroundColor Yellow
kubectl @kubectlArgs -n $Namespace get hpa
Write-Host ""

for ($i = 1; $i -le $Workers; $i++) {
    $podName = "loadtest-$i"
    kubectl @kubectlArgs -n $Namespace delete pod $podName --ignore-not-found --wait=$false | Out-Null

    # hey : generateur de charge HTTP en Go, image publique legere.
    #   -z duree  -c parallelisme  -host nom d'hote
    #
    # On utilise l'option dediee -host, et surtout PAS -H "Host: ...".
    # En Go, le champ Host d'une requete HTTP ne se definit pas via la table
    # des en-tetes : un -H "Host: ..." est silencieusement ignore, la requete
    # part avec le nom DNS de l'URL, et l'ingress (qui route par nom d'hote)
    # repond 404 a toutes les requetes. La charge semble alors tourner
    # normalement alors qu'aucune requete n'atteint l'application.
    #
    # L'image williamyeh/hey a "/hey" comme ENTRYPOINT : on ne passe donc PAS
    # --command, sinon /hey serait remplace au lieu de recevoir ses arguments.
    # (Note : ghcr.io/rakyll/hey, souvent citee, renvoie 403 en acces anonyme.)
    kubectl @kubectlArgs -n $Namespace run $podName `
        --image=williamyeh/hey:latest `
        --labels="app=dotnetgigs-loadtest" `
        --restart=Never `
        -- -z $Duration -c $Concurrency -host dotnetgigs.localhost $target | Out-Null

    if ($LASTEXITCODE -ne 0) { throw "Echec du lancement de $podName" }
    Write-Host "  generateur $podName lance" -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "Charge en cours. Suivi du HPA (Ctrl+C pour arreter l'affichage) :" -ForegroundColor Cyan
Write-Host ""
Write-Host "  kubectl -n $Namespace get hpa -w" -ForegroundColor DarkGray
Write-Host "  kubectl -n $Namespace get pods -l app.kubernetes.io/component=jobs-api -w" -ForegroundColor DarkGray
Write-Host ""
Write-Host "Nettoyage une fois la demonstration terminee :" -ForegroundColor Cyan
Write-Host "  .\scripts\load-test.ps1 -Cleanup$(if ($Context) { " -Context $Context" })" -ForegroundColor DarkGray
Write-Host ""
