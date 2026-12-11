# DotNetGigs — Conteneurisation et orchestration Kubernetes

Déploiement de la plateforme DotNetGigs (application web MVC + trois microservices REST
+ SQL Server + Redis + RabbitMQ) sur Kubernetes, avec supervision Prometheus et Grafana,
journalisation centralisée EFK, cloisonnement réseau et déploiement automatisé par Helm.

> **Projet Ynov — Conteneurisation et Orchestration.**
> Groupe : DHOLKAWALA Murtaza, MEGNI SOLEFACK Jessie, BORICAUD Anthony, DEUMAGAM HAPPI Danièle.
> Énoncé complet : [projet.md](projet.md)

---

## Table des matières

1. [Architecture](#1-architecture)
2. [Prérequis](#2-prérequis)
3. [Démarrage rapide](#3-démarrage-rapide)
4. [Construire les images](#4-construire-les-images)
5. [Déployer sur un cluster vierge](#5-déployer-sur-un-cluster-vierge)
6. [Accéder aux applications](#6-accéder-aux-applications)
7. [Vérifier l'état du cluster](#7-vérifier-létat-du-cluster)
8. [Décisions techniques](#8-décisions-techniques)
9. [Structure du dépôt](#9-structure-du-dépôt)
10. [Dépannage](#10-dépannage)

---

## 1. Architecture

Schéma détaillé : [docs/architecture.svg](docs/architecture.svg) (vectoriel)
ou [docs/architecture.png](docs/architecture.png) (1770 px, pour les supports de présentation).

![Architecture DotNetGigs](docs/architecture.png)

```
                        INTERNET / POSTE CLIENT
                                  │
                            HTTPS uniquement
                      (certificat auto-signé, 308 si HTTP)
                                  │
          ┌───────────────────────▼────────────────────────┐
          │  Ingress nginx          namespace ingress-nginx│
          │  (prérequis du cluster, PAS dans le chart)     │
          └───────────────────────┬────────────────────────┘
                                  │ HTTP :80
╔═════════════════════════════════▼══════════════════════════════════════╗
║ namespace dotnetgigs                        refus par défaut en entrée ║
║                                                                        ║
║   ┌──────────────┐                                                     ║
║   │  web  (×2)   │  ASP.NET Core MVC — SEUL service exposé             ║
║   └──┬────────┬──┘                                                     ║
║      │        │                                                        ║
║      │ HTTP   │ HTTP                                                   ║
║      ▼        ▼                                                        ║
║ ┌─────────┐ ┌──────────────┐        ┌────────────────────┐             ║
║ │jobs-api │ │ identity-api │        │  applicants-api    │             ║
║ │  (×2)   │ │              │        │  AUCUN flux HTTP   │             ║
║ │  + HPA  │ │ + ServiceAcc │        │  entrant           │             ║
║ └──┬───┬──┘ └───┬──────┬───┘        └─────┬──────┬───────┘             ║
║    │   │        │      │                  │      │                     ║
║    │   │ AMQP   │ AMQP │ 6379             │ AMQP │ 1433                ║
║    │   └────────┼──────┼──────┐           │      │                     ║
║    │ 1433       │      ▼      ▼           │      │                     ║
║    │            │  ┌────────┐ ┌──────────────┐   │                     ║
║    │            │  │user-   │ │  rabbitmq    │◄──┘                     ║
║    │            │  │data    │ │  (bus)       │                         ║
║    │            │  │(Redis) │ └──────────────┘                         ║
║    │            │  └────────┘                                          ║
║    ▼            │                                                      ║
║ ┌────────────────────┐                                                 ║
║ │  sql-data          │  SQL Server 2017 — StatefulSet + PVC            ║
║ │  dotnetgigs.jobs   │                                                 ║
║ │  dotnetgigs.appl.  │                                                 ║
║ └────────────────────┘                                                 ║
╚════════════════════════════════════════════════════════════════════════╝
      │                                              │
      │ métriques                                    │ logs (stdout)
      ▼                                              ▼
┌──────────────────┐                   ┌──────────────────────────┐
│ ns monitoring    │                   │ ns logging               │
│ Prometheus       │                   │ Fluent Bit (DaemonSet)   │
│ kube-state-metr. │                   │   → Elasticsearch        │
│ node-exporter    │                   │   → Kibana               │
│ Grafana (vue)    │                   │                          │
└──────────────────┘                   └──────────────────────────┘
```

### Relations réelles entre services

Ces liaisons ont été établies en lisant le code, et **une d'entre elles diffère de l'énoncé** :

| Appelant | Appelé | Protocole | Source |
|---|---|---|---|
| `web` | `jobs-api` | HTTP | [Web/Services/JobService.cs](appscore/Web/Services/JobService.cs) |
| `web` | `identity-api` | HTTP | [Web/Services/IdentityService.cs](appscore/Web/Services/IdentityService.cs) |
| `jobs-api` | `applicants-api` | **AMQP** (RabbitMQ / MassTransit) | [Jobs.Api/Startup.cs:38](appscore/Services/Jobs.Api/Startup.cs#L38) |
| `jobs-api`, `applicants-api` | `sql-data` | TDS 1433 | chaînes de connexion |
| `identity-api` | `user-data` (Redis) | 6379 | [Identity.Api/Startup.cs:43](appscore/Services/Identity.Api/Startup.cs#L43) |

> **`web` n'appelle jamais `applicants-api` en HTTP.** L'énoncé décrit `web` comme
> consommateur de `applicants.api`, mais le code de `web` ne connaît que
> `IdentityApiUrl` et `JobsApiUrl`. Le lien passe par RabbitMQ : `jobs-api` publie un
> événement lors d'une candidature, `applicants-api` le consomme. Les NetworkPolicy
> refusent donc explicitement le flux `web → applicants-api`.

### Renommage imposé par Kubernetes

Les noms de Services Kubernetes doivent respecter la RFC 1035 et **ne peuvent pas
contenir de point**. Les noms de l'énoncé sont donc convertis, et les variables
d'environnement des applications surchargées en conséquence :

| Énoncé | Kubernetes |
|---|---|
| `jobs.api` | `jobs-api` |
| `applicants.api` | `applicants-api` |
| `identity.api` | `identity-api` |
| `sql.data` | `sql-data` |
| `user.data` | `user-data` |

---

## 2. Prérequis

| Outil | Version testée | Rôle |
|---|---|---|
| Docker Desktop | 29.8 | construction des images, moteur de kind |
| kubectl | 1.36 | pilotage du cluster |
| Helm | 3.17 | déploiement |
| kind | 0.27 | cluster local (option locale uniquement) |
| Azure CLI | — | cluster AKS (option Azure uniquement) |

Installation des outils sous Windows :

```powershell
winget install Kubernetes.kubectl Helm.Helm Kubernetes.kind
```

> En cas d'échec de `winget` (élévation refusée), les binaires portables
> fonctionnent sans droits administrateur :
> `kind` est un simple `.exe` ([releases](https://github.com/kubernetes-sigs/kind/releases)),
> `helm` une archive ZIP ([get.helm.sh](https://get.helm.sh/)). Les déposer dans un
> dossier du `PATH` utilisateur suffit.

**Ressources minimales** : 8 Go de RAM alloués à Docker et 4 CPU.
SQL Server exige à lui seul 2 Go. La configuration de référence du projet a été
validée sur une machine à 4 CPU et 12,4 Go alloués à Docker.

---

## 3. Démarrage rapide

Cluster local complet, de zéro à l'application accessible :

```powershell
# 1. Cluster kind à 3 nœuds, avec Calico (indispensable aux NetworkPolicy)
kind create cluster --config infra/kind/kind-cluster.yaml

# 2. Prérequis du cluster : Calico, ingress-nginx, metrics-server
.\scripts\bootstrap-cluster.ps1 -Context kind-dotnetgigs -Target kind

# 3. Images
.\scripts\build-images.ps1
.\scripts\load-images-kind.ps1

# 4. Certificat SSL auto-signé
.\scripts\generate-tls-cert.ps1 -Context kind-dotnetgigs

# 5. Application
helm --kube-context kind-dotnetgigs upgrade --install dotnetgigs charts/dotnetgigs `
  --namespace dotnetgigs --create-namespace `
  -f charts/dotnetgigs/values-kind.yaml

# 6. Supervision et journalisation (optionnel, voir sections dédiées)
.\scripts\deploy-observability.ps1 -Context kind-dotnetgigs
```

Compter **5 à 10 minutes** pour que tous les pods soient `Ready` : SQL Server doit créer
ses deux bases avant que `jobs-api` et `applicants-api` passent prêts, car leurs sondes
de démarrage interrogent réellement la base.

---

## 4. Construire les images

### Les cinq images du projet

```powershell
.\scripts\build-images.ps1
```

| Image | Dockerfile | Base |
|---|---|---|
| `dotnetgigs/web:1.0.0` | [Web/Dockerfile](appscore/Web/Dockerfile) | `aspnet:2.1-stretch-slim` |
| `dotnetgigs/jobs-api:1.0.0` | [Services/Jobs.Api/Dockerfile](appscore/Services/Jobs.Api/Dockerfile) | `aspnet:2.1-stretch-slim` |
| `dotnetgigs/applicants-api:1.0.0` | [Services/Applicants.Api/Dockerfile](appscore/Services/Applicants.Api/Dockerfile) | `aspnet:2.1-stretch-slim` |
| `dotnetgigs/identity-api:1.0.0` | [Services/Identity.Api/Dockerfile](appscore/Services/Identity.Api/Dockerfile) | `aspnet:2.1-stretch-slim` |
| `dotnetgigs/sql-data:1.0.0` | [Database/Dockerfile](appscore/Database/Dockerfile) | `mssql/server:2017-latest` |

Redis et RabbitMQ utilisent les images publiques officielles, non reconstruites.

Le tag `latest` est volontairement évité : Kubernetes force alors
`imagePullPolicy: Always`, ce qui rend impossible l'usage d'images locales avec kind.

### Envoi vers le dépôt privé

```powershell
docker login
.\scripts\build-images.ps1 -Registry docker.io/VOTRE_COMPTE
.\scripts\push-images.ps1  -Registry docker.io/VOTRE_COMPTE
```

> **Attention** : sur Docker Hub, un `docker push` crée le dépôt en **public**.
> Il faut le basculer en privé depuis l'interface web
> (dépôt → Settings → Make private). Le script le rappelle en fin d'exécution.

Puis le secret permettant au cluster de tirer ces images :

```powershell
.\scripts\create-pull-secret.ps1 -Username VOTRE_COMPTE -Context VOTRE_CONTEXTE
```

Avec Azure Container Registry attaché au cluster AKS
(`az aks update --attach-acr`), ce secret est inutile : l'identité managée du
cluster suffit.

### Vérification locale sans Kubernetes

Le `docker-compose.yml` reste fonctionnel et sert de référence pour les liaisons
entre services :

```powershell
docker compose -f appscore/docker-compose.yml up -d
# web            http://localhost:8080
# jobs.api       http://localhost:8083/api/jobs
# applicants.api http://localhost:8081/api/applicants
# rabbitmq       http://localhost:15672
docker compose -f appscore/docker-compose.yml down
```

---

## 5. Déployer sur un cluster vierge

### 5.1 Cluster local (kind)

```powershell
kind create cluster --config infra/kind/kind-cluster.yaml
```

Le cluster comporte **3 nœuds** étiquetés pour les règles d'affinité :

| Nœud | Étiquette | Rôle |
|---|---|---|
| `dotnetgigs-control-plane` | `role=edge` | plan de contrôle + ingress controller |
| `dotnetgigs-worker` | `role=apps` | microservices sans état |
| `dotnetgigs-worker2` | `role=data` | SQL Server, Redis, RabbitMQ, supervision |

Deux points de configuration méritent attention dans
[infra/kind/kind-cluster.yaml](infra/kind/kind-cluster.yaml) :

- **`disableDefaultCNI: true` + Calico.** Le CNI par défaut de kind (kindnet)
  **n'implémente pas les NetworkPolicy** : il les accepte sans jamais les appliquer.
  Sans Calico, le cloisonnement réseau serait purement décoratif.
- **Métriques du plan de contrôle.** `kube-scheduler`, `kube-controller-manager` et
  etcd n'écoutent que sur `127.0.0.1` par défaut, donc inaccessibles depuis un pod.
  Des `kubeadmConfigPatches` les font écouter sur toutes les interfaces du nœud.

Puis les prérequis :

```powershell
.\scripts\bootstrap-cluster.ps1 -Context kind-dotnetgigs -Target kind
```

### 5.2 Cluster Azure AKS

```powershell
az group create --name rg-dotnetgigs --location francecentral

# --network-policy calico est INDISPENSABLE : sans cette option, les
# NetworkPolicy du chart sont acceptées mais jamais appliquées.
az aks create `
  --resource-group rg-dotnetgigs --name aks-dotnetgigs `
  --node-count 3 --node-vm-size Standard_D2s_v3 `
  --network-plugin azure --network-policy calico `
  --generate-ssh-keys

az aks get-credentials --resource-group rg-dotnetgigs --name aks-dotnetgigs

# Étiquetage des nœuds, pour que les règles d'affinité du chart s'appliquent
kubectl label nodes --all role=apps
kubectl label node <UN_NOEUD> role=data --overwrite

.\scripts\bootstrap-cluster.ps1 -Context aks-dotnetgigs -Target aks
```

Récupérer l'IP publique attribuée à l'ingress, puis déployer :

```powershell
kubectl -n ingress-nginx get svc ingress-nginx-controller   # noter EXTERNAL-IP

.\scripts\generate-tls-cert.ps1 -DnsName dotnetgigs.<IP>.nip.io -Context aks-dotnetgigs

helm --kube-context aks-dotnetgigs upgrade --install dotnetgigs charts/dotnetgigs `
  --namespace dotnetgigs --create-namespace `
  -f charts/dotnetgigs/values-aks.yaml `
  --set global.imageRegistry=docker.io/VOTRE_COMPTE `
  --set ingress.host=dotnetgigs.<IP>.nip.io
```

`nip.io` résout automatiquement `<n-importe-quoi>.<IP>.nip.io` vers cette IP :
aucun nom de domaine à acheter.

### 5.3 Le chart Helm

```
charts/dotnetgigs/
├── Chart.yaml
├── values.yaml              # référence commentée de TOUS les paramètres
├── values-kind.yaml         # surcharges cluster local
├── values-aks.yaml          # surcharges production Azure
└── templates/
    ├── _helpers.tpl         # étiquettes, images, génération de l'affinité
    ├── microservices.yaml   # Deployments + Services (boucle sur les values)
    ├── infrastructure.yaml  # StatefulSets + Services + PVC
    ├── secret-sql.yaml      # mot de passe et chaînes de connexion
    ├── rbac-identity.yaml   # ServiceAccount dédié + Role + RoleBinding
    ├── ingress.yaml         # Ingress HTTPS (SANS controller, cf. énoncé)
    ├── hpa.yaml             # HorizontalPodAutoscaler
    ├── networkpolicies.yaml # cloisonnement réseau
    ├── pdb.yaml             # PodDisruptionBudget
    └── NOTES.txt            # instructions affichées après déploiement
```

Le chart produit **30 ressources** avec `values-kind.yaml` (34 avec `values-aks.yaml`,
qui active davantage de HPA et de PodDisruptionBudget) :

```powershell
helm template dotnetgigs charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml |
  Select-String '^kind:' | Group-Object Line | Sort-Object Count -Descending
```

| Type | kind | AKS |
|---|---|---|
| Service | 7 | 7 |
| NetworkPolicy | 7 | 7 |
| Deployment | 4 | 4 |
| StatefulSet | 3 | 3 |
| PodDisruptionBudget | 2 | 4 |
| HorizontalPodAutoscaler | 1 | 3 |
| Ingress, Secret, ServiceAccount, ConfigMap, Role, RoleBinding | 1 chacun | 1 chacun |

Conformément à l'énoncé, il **ne contient pas de contrôleur d'ingress** : celui-ci est un
prérequis du cluster. Seul `ingressClassName: nginx` y fait référence, pour désigner le
contrôleur à utiliser.

Validation avant déploiement :

```powershell
helm lint charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml
helm template dotnetgigs charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml | `
  kubectl apply -f - --dry-run=server -n dotnetgigs
```

### 5.4 Supervision et journalisation

```powershell
.\scripts\deploy-observability.ps1 -Context kind-dotnetgigs
```

Ou manuellement :

```powershell
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add elastic https://helm.elastic.co
helm repo add fluent https://fluent.github.io/helm-charts
helm repo update

helm upgrade --install prometheus prometheus-community/prometheus `
  -n monitoring --create-namespace -f infra/monitoring/prometheus-values.yaml

# Grafana : le tableau de bord est versionné dans le dépôt, puis chargé par le
# conteneur annexe qui surveille les ConfigMap étiquetées grafana_dashboard=1.
kubectl -n monitoring create configmap grafana-dashboard-dotnetgigs `
  --from-file=dotnetgigs.json=infra/monitoring/grafana-dashboard-dotnetgigs.json
kubectl -n monitoring label configmap grafana-dashboard-dotnetgigs grafana_dashboard=1
helm upgrade --install grafana grafana-community/grafana --version 15.0.0 `
  -n monitoring -f infra/monitoring/grafana-values.yaml

helm upgrade --install elasticsearch elastic/elasticsearch --version 7.17.3 `
  -n logging --create-namespace -f infra/logging/elasticsearch-values.yaml

helm upgrade --install kibana elastic/kibana --version 7.17.3 `
  -n logging -f infra/logging/kibana-values.yaml

helm upgrade --install fluent-bit fluent/fluent-bit `
  -n logging -f infra/logging/fluent-bit-values.yaml

# Vue de données, recherches sauvegardées et tableau de bord Kibana
.\scripts\setup-kibana-dashboards.ps1 -Context kind-dotnetgigs
```

---

## 6. Accéder aux applications

### Application web (seul service exposé)

| Cluster | URL | Remarque |
|---|---|---|
| kind local | `https://dotnetgigs.localhost:8443` | ports hôte 8000/8443 |
| AKS | `https://dotnetgigs.<IP>.nip.io` | ports standards 80/443 |

Le certificat étant auto-signé, le navigateur affiche un avertissement : c'est attendu.
Toute requête HTTP reçoit une **redirection 308 vers HTTPS**.

> **Pourquoi 8000/8443 en local ?** Les ports 80 et 443 de la machine sont souvent déjà
> occupés par le Kubernetes intégré de Docker Desktop. Pour utiliser les ports standards,
> désactiver Kubernetes dans Docker Desktop puis remettre `hostPort: 80` / `443` dans
> [infra/kind/kind-cluster.yaml](infra/kind/kind-cluster.yaml) et recréer le cluster.

> **`dotnetgigs.localhost` et les clients en ligne de commande.** Les navigateurs
> résolvent `*.localhost` vers 127.0.0.1, mais **pas le résolveur DNS de Windows**.
> Pour `curl`, utiliser `--resolve` :
> ```powershell
> curl.exe -k --resolve dotnetgigs.localhost:8443:127.0.0.1 https://dotnetgigs.localhost:8443/
> ```
> Ou ajouter `127.0.0.1 dotnetgigs.localhost` au fichier
> `C:\Windows\System32\drivers\etc\hosts` (droits administrateur requis).

### Services internes

Aucun n'est exposé à l'extérieur : Services en `ClusterIP`, aucune règle d'Ingress.
Accès ponctuel par redirection de port :

| Service | Commande | Puis |
|---|---|---|
| jobs-api | `kubectl -n dotnetgigs port-forward svc/jobs-api 8083:80` | `http://localhost:8083/api/jobs` |
| applicants-api | `kubectl -n dotnetgigs port-forward svc/applicants-api 8081:80` | `http://localhost:8081/api/applicants` |
| identity-api | `kubectl -n dotnetgigs port-forward svc/identity-api 8084:80` | `http://localhost:8084/api/users/1` |
| RabbitMQ | `kubectl -n dotnetgigs port-forward svc/rabbitmq 15672:15672` | `http://localhost:15672` (guest/guest) |
| SQL Server | `kubectl -n dotnetgigs port-forward svc/sql-data 1433:1433` | `sa` / cf. Secret |
| **Prometheus** | `kubectl -n monitoring port-forward svc/prometheus-server 9090:80` | `http://localhost:9090` |
| **Grafana** | `kubectl -n monitoring port-forward svc/grafana 3000:80` | `http://localhost:3000` (`admin` / `dotnetgigs`) |
| **Kibana** | `kubectl -n logging port-forward svc/kibana-kibana 5601:5601` | `http://localhost:5601` |

`identity-api` n'expose pas de `GET /api/users` (liste) : seuls
`GET /api/users/{id}`, `GET /api/users/applicationcount/{id}` et `POST /api/users`
existent. Un 404 sur `/api/users` est donc normal.

### Ports internes du cluster

| Service | Port | Protocole |
|---|---|---|
| `web`, `jobs-api`, `applicants-api`, `identity-api` | 80 | HTTP |
| `sql-data` | 1433 | TDS |
| `user-data` | 6379 | Redis |
| `rabbitmq` | 5672 / 15672 | AMQP / management |

---

## 7. Vérifier l'état du cluster

### Vue d'ensemble

```powershell
# Pods, avec leur composant et leur étage logique
kubectl -n dotnetgigs get pods -o wide -L app.kubernetes.io/component,dotnetgigs.io/tier

# Toutes les ressources du chart
kubectl -n dotnetgigs get all,ingress,networkpolicy,pdb,secret,sa

# Nœuds et leurs étiquettes d'affinité
kubectl get nodes -L role
```

### Sondes de préparation et de vivacité

**Vingt sondes** au total : six de démarrage, sept de préparation, sept de vivacité.
Seul `user-data` (Redis) n'a pas de sonde de démarrage, étant prêt en moins d'une
seconde. Les sondes de préparation de `jobs-api` et `applicants-api` **interrogent
réellement la base de données** : un pod n'entre dans son Service que lorsqu'il peut
effectivement servir.

```powershell
# Détail des sondes d'un service
kubectl -n dotnetgigs get deploy jobs-api -o jsonpath='{.spec.template.spec.containers[0].readinessProbe}' | ConvertFrom-Json

# Un pod non prêt ? La raison est dans les événements
kubectl -n dotnetgigs describe pod <POD> | Select-String "Readiness|Liveness|Startup"

# Comptage des sondes sur le rendu du chart : 6 / 7 / 7
helm template dotnetgigs charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml |
  Select-String 'startupProbe:|readinessProbe:|livenessProbe:' |
  Group-Object { $_.Line.Trim() } | Select-Object Count,Name
```

| Composant | Démarrage | Préparation | Vivacité |
|---|---|---|---|
| `web` | `GET /` | `GET /` | TCP 80 |
| `jobs-api` | `GET /api/jobs` | `GET /api/jobs` | TCP 80 |
| `applicants-api` | `GET /api/applicants` | `GET /api/applicants` | TCP 80 |
| `identity-api` | `GET /api/users/applicationcount/k8s-probe` | idem | TCP 80 |
| `sql-data` | `sqlcmd` : les 2 bases existent | idem | TCP 1433 |
| `user-data` | — | `redis-cli ping` | `redis-cli ping` |
| `rabbitmq` | `rabbitmq-diagnostics ping` | `check_port_connectivity` | `ping` |

> Les sondes de **vivacité** sont volontairement de simples tests TCP. Si une API en
> aval ralentit, on ne veut pas tuer un pod `web` qui fonctionne parfaitement : la sonde
> de **préparation** suffit à le retirer du Service.

### Ressources : demandes, limites et consommation réelle

```powershell
kubectl -n dotnetgigs top pods
kubectl -n dotnetgigs describe node dotnetgigs-worker | Select-String "Allocated|cpu|memory"
```

Valeurs déclarées (CPU, mémoire **et stockage éphémère**, conformément à l'énoncé) :

| Composant | Demandes | Limites |
|---|---|---|
| `web` | 4m / 900Mi | 1 / 2000Mi |
| `jobs-api` | 500m / 500Mi | 1 / 1500Mi |
| `applicants-api` | 500m / 500Mi | 1 / 1500Mi |
| `identity-api` | 500m / 500Mi | 1 / 1500Mi |
| `user-data` | 4m / 500Mi | 500m / 1Gi |
| `sql-data` | 500m / 2Gi | 1500m / 3Gi |
| `rabbitmq` | 100m / 300Mi | 500m / 1Gi |

Le redémarrage automatique est assuré par `restartPolicy: Always`, valeur par défaut
des pods gérés par un Deployment ou un StatefulSet.

### Règles d'affinité

```powershell
kubectl -n dotnetgigs get pods `
  -o custom-columns=POD:.metadata.name,NOEUD:.spec.nodeName --sort-by=.spec.nodeName
```

Trois mécanismes combinés, tous en mode **préféré** et non obligatoire :

- **`podAffinity`** — co-localisation des pods qui échangent beaucoup
  (`web` ↔ `jobs-api`/`applicants-api`, les API ↔ `sql-data`,
  `identity-api` ↔ `user-data`). Le trafic reste intra-nœud.
- **`nodeAffinity`** — les microservices préfèrent `role=apps`, les composants avec
  état `role=data`.
- **`podAntiAffinity`** — les réplicas d'un même service se répartissent sur des nœuds
  différents (haute disponibilité).

> Des règles **obligatoires** se contrediraient sur un cluster à 3 nœuds (`web` veut
> être avec `jobs-api`, qui veut être avec `sql-data`, lui-même sur le nœud `data`) et
> laisseraient les pods en `Pending`. Les poids hiérarchisent les préférences sans
> jamais bloquer l'ordonnancement.

### Autoscaling (HPA)

```powershell
kubectl -n dotnetgigs get hpa -w
```

```powershell
# Démonstration de montée en charge
.\scripts\load-test.ps1 -Context kind-dotnetgigs -Workers 3 -Duration 420s
# ... observer kubectl -n dotnetgigs get hpa -w
.\scripts\load-test.ps1 -Context kind-dotnetgigs -Cleanup
```

Relevé sur le cluster local (4 CPU alloués à Docker, piles de supervision et de
journalisation actives) :

| Temps | CPU | Réplicas `jobs-api` |
|---|---|---|
| t+0 s | 0 % / 70 % | 2 |
| t+85 s | 50 % / 70 % | 2 |
| t+137 s | 62 % / 70 % | 2 |
| t+222 s | 72 % / 70 % | 2 |
| t+421 s | **74 % / 70 %** | 2 |
| t+463 s | 0 % / 70 % | 2 |

Charge effectivement appliquée : **128 010 requêtes en 420 s** (305 req/s), dont
126 368 en 200 et 1 642 en 500.

**Le HPA n'a pas monté en charge, et c'est le comportement correct.** Kubernetes
applique une tolérance par défaut de 10 % (`--horizontal-pod-autoscaler-tolerance=0.1`) :
le seuil d'action réel est donc **77 %**, et un pic à 74 % tombe dans la zone morte.
`kubectl describe hpa jobs-api` le confirme — `ScalingActive: True / ValidMetricFound`,
et `Events: <none>`.

Deux raisons pour lesquelles le CPU de `jobs-api` plafonne à 74 % sur cette machine :

- **Les trois nœuds kind ne partitionnent pas le CPU.** Chacun déclare `4000m` parce
  qu'ils voient tous les 4 CPU de l'hôte et se les disputent. Pendant la charge, ces
  4 CPU sont partagés entre les 3 générateurs, nginx, les 2 pods `web`, les 3 API,
  SQL Server et l'ensemble des piles `monitoring` et `logging`.
- **La collecte de logs amplifie la charge d'un facteur 10.** Les 128 010 requêtes ont
  produit **1 373 421 documents** dans Elasticsearch (ASP.NET Core écrit une dizaine de
  lignes par requête au niveau `Information`), soit environ 2 290 documents par seconde
  à parser et expédier — sur le même budget CPU que l'application.

Pour une démonstration de montée en charge fiable, éteindre la pile de journalisation
le temps du test, puis la rallumer :

```powershell
kubectl -n logging scale statefulset dotnetgigs-logs-master --replicas=0
kubectl -n logging scale deploy kibana-kibana --replicas=0
kubectl -n logging patch ds fluent-bit `
  -p '{"spec":{"template":{"spec":{"nodeSelector":{"demo/hpa":"off"}}}}}'

# ... test de charge ...

kubectl -n logging patch ds fluent-bit --type=json `
  -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
kubectl -n logging scale statefulset dotnetgigs-logs-master --replicas=1
kubectl -n logging scale deploy kibana-kibana --replicas=1
```

Un DaemonSet ne se met pas à zéro réplica : on lui donne un sélecteur de nœud
qu'aucun nœud ne satisfait.

Si la colonne `TARGETS` affiche `<unknown>`, metrics-server est absent ou mal
configuré (sur kind, `--kubelet-insecure-tls` est indispensable).

### Cloisonnement réseau

```powershell
kubectl -n dotnetgigs get networkpolicies
```

Vérification empirique — un flux refusé se traduit par un **délai d'attente**
(paquets silencieusement rejetés), code de retour 124 :

```powershell
# DOIT échouer : web n'a pas le droit de joindre la base
kubectl -n dotnetgigs exec deploy/web -- timeout 5 bash -c "</dev/tcp/sql-data/1433"

# DOIT réussir : jobs-api y a droit
kubectl -n dotnetgigs exec deploy/jobs-api -- timeout 5 bash -c "</dev/tcp/sql-data/1433"
```

Résultats obtenus sur le cluster de référence :

| Flux testé | Attendu | Résultat |
|---|---|---|
| `web` → `sql-data:1433` | refusé | bloqué |
| `web` → `user-data:6379` | refusé | bloqué |
| `web` → `applicants-api:80` | refusé | bloqué |
| `web` → `jobs-api:80` | autorisé | autorisé |
| `jobs-api` → `sql-data:1433` | autorisé | autorisé |

Les sondes du kubelet continuent de fonctionner malgré la politique de refus par
défaut : Calico laisse passer le trafic provenant du nœud vers ses pods locaux.

### RBAC

```powershell
kubectl -n dotnetgigs get sa,role,rolebinding

# Les droits sont-ils bien limités ?
$SA = "system:serviceaccount:dotnetgigs:identity-api"
kubectl auth can-i --as=$SA get configmaps/identity-api-config -n dotnetgigs   # yes
kubectl auth can-i --as=$SA get configmaps                     -n dotnetgigs   # no
kubectl auth can-i --as=$SA get secrets                        -n dotnetgigs   # no
kubectl auth can-i --as=$SA list pods                          -n dotnetgigs   # no
kubectl auth can-i --as=$SA delete configmaps                  -n dotnetgigs   # no
```

Noter que `get configmaps` **sans nom** répond `no` : le Role porte
`resourceNames: ["identity-api-config"]`, donc seule la ConfigMap nommée est
accessible. C'est la démonstration la plus parlante du moindre privilège, et il faut
interroger la ressource nommée pour obtenir `yes`.

`identity-api` dispose d'un ServiceAccount dédié dont le Role autorise uniquement
`get`/`list`/`watch` sur **une seule ConfigMap nommée**. Les autres microservices se
voient retirer le montage automatique du jeton
(`automountServiceAccountToken: false`), n'ayant aucun besoin de l'API Kubernetes.

### Prometheus

```powershell
kubectl -n monitoring port-forward svc/prometheus-server 9090:80
# http://localhost:9090/targets   —  menu Status > Target health
```

> **Le menu ne s'appelle plus « Targets ».** Prometheus 3.x a réécrit son interface :
> l'entrée est désormais **Status > Target health**, et la page regroupe les cibles par
> pool de collecte repliable, avec un filtre de santé. L'URL `/targets` fonctionne
> toujours et reste le chemin le plus direct.

Sans navigateur, la liste complète des cibles et de leur santé :

```powershell
$j = (kubectl -n monitoring exec deploy/prometheus-server -c prometheus-server -- `
      wget -qO- 'localhost:9090/api/v1/targets?state=active') | ConvertFrom-Json

$j.data.activeTargets | Sort-Object { $_.labels.job } |
  ForEach-Object { "{0,-32} {1,-6} {2}" -f $_.labels.job, $_.health, $_.scrapeUrl }
```

Les **18 cibles de collecte** doivent être `up` :

| Catégorie | Cible | Exigence couverte |
|---|---|---|
| État du cluster | `kube-state-metrics` | métriques de l'état du cluster |
| Ressources nœuds | `node-exporter` (×3) | métriques de ressources des nœuds |
| Ressources pods | `cadvisor` (×3) | métriques de ressources des pods |
| Plan de contrôle | `apiserver`, `kube-scheduler`, `kube-controller-manager`, `etcd` | métriques de travail du plan de contrôle |

Requêtes de contrôle à saisir dans Prometheus :

```promql
kube_deployment_status_replicas{namespace="dotnetgigs"}       # état des Deployments
kube_pod_container_status_restarts_total{namespace="dotnetgigs"}  # redémarrages
sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="dotnetgigs"}[5m]))
node_memory_MemAvailable_bytes                                # mémoire des nœuds
scheduler_schedule_attempts_total                             # travail du scheduler
workqueue_adds_total                                          # travail du controller-manager
etcd_server_has_leader                                        # santé d'etcd
```

> `kube-state-metrics` et `metrics-server` ne font **pas** la même chose :
> `metrics-server` ne fournit que la consommation CPU/mémoire (pour le HPA et
> `kubectl top`), tandis que `kube-state-metrics` expose l'état des objets Kubernetes
> (réplicas souhaités/disponibles, redémarrages, pods en attente, état des PVC).
> L'énoncé demande les deux.

> Sur **AKS**, les trois cibles `kube-scheduler`, `kube-controller-manager` et `etcd`
> resteront `down` : le plan de contrôle est opéré par Azure et n'est pas accessible.
> C'est normal ; Azure expose ces métriques via Azure Monitor.

### Grafana

```powershell
kubectl -n monitoring port-forward svc/grafana 3000:80
# http://localhost:3000  —  admin / dotnetgigs
```

Le tableau de bord **DotNetGigs - État de la plateforme** s'ouvre directement à la
connexion (`default_home_dashboard_path`). Il est organisé en cinq blocs, qui répondent
chacun à une exigence de l'énoncé :

| Bloc | Contenu | Exigence couverte |
|---|---|---|
| État de la plateforme | pods prêts / souhaités, redémarrages sur 1 h, réplicas du HPA, CPU et mémoire du namespace | état du cluster |
| Ressources par pod | CPU et mémoire par pod (cadvisor) | métriques de ressources des pods |
| Demandes et limites | CPU en % de la **demande** (le calcul exact du HPA, avec la ligne de cible à 70 %), mémoire en % de la **limite** | dimensionnement des ressources |
| Disponibilité et autoscaling | réplicas courants / min / max du HPA, redémarrages par conteneur | scalabilité, redémarrage automatique |
| Nœuds et plan de contrôle | CPU et mémoire par nœud, travail du scheduler et du controller-manager, etcd et serveur d'API | métriques des nœuds et du plan de contrôle |

Deux propriétés de cette installation méritent d'être signalées au jury :

- **Grafana est sans état.** Aucun volume persistant : la source de données et le
  tableau de bord sont provisionnés au démarrage depuis le dépôt
  ([infra/monitoring/grafana-values.yaml](infra/monitoring/grafana-values.yaml) et
  [infra/monitoring/grafana-dashboard-dotnetgigs.json](infra/monitoring/grafana-dashboard-dotnetgigs.json)).
  Un cluster vierge retrouve donc exactement le même tableau de bord — même logique que
  le chart Helm de l'application. Contrepartie assumée : un panneau créé à la main dans
  l'interface est perdu au redémarrage du pod ; pour le garder, il faut l'exporter en
  JSON et le versionner.
- **Prometheus reste la source de vérité.** Grafana n'est qu'une façade de lecture, et
  sa source de données est déclarée non modifiable (`editable: false`) pour qu'une
  manipulation en direct ne casse pas la démonstration.

```powershell
# Le tableau de bord a-t-il bien été chargé par le conteneur annexe ?
kubectl -n monitoring get configmap -l grafana_dashboard=1
kubectl -n monitoring logs deploy/grafana -c grafana-sc-dashboard --tail=20
```

### Logs (EFK)

```powershell
kubectl -n logging port-forward svc/kibana-kibana 5601:5601
# http://localhost:5601/app/dashboards
```

Objets Kibana fournis, versionnés dans
[infra/logging/kibana-saved-objects.ndjson](infra/logging/kibana-saved-objects.ndjson) :

| Objet | Rôle |
|---|---|
| Vue de données `dotnetgigs-*` | champ temporel `@timestamp` |
| Tableau de bord **DotNetGigs - Logs applicatifs** | volume par service, répartition par niveau, flux, erreurs |
| Recherche **Logs applicatifs (tous services)** | flux filtrable par service |
| Recherche **Erreurs applicatives (level=ERROR / HTTP 5xx)** | le filtre d'erreurs demandé |

Import sur un cluster vierge :

```powershell
.\scripts\setup-kibana-dashboards.ps1 -Context <CONTEXTE> -ImportOnly
```

Champs disponibles pour les recherches :

| Champ | Exemple | Usage |
|---|---|---|
| `kubernetes.labels.app_kubernetes_io/component` | `web`, `jobs-api` | filtrer par service |
| `level` | `INFO`, `WARNING`, `ERROR`, `CRITICAL` | filtrer les erreurs |
| `aspnet_level` | `info`, `warn`, `fail`, `crit` | niveau brut ASP.NET |
| `logger` | `Microsoft.AspNetCore.Diagnostics...` | origine du message |
| `kubernetes.host` | `dotnetgigs-worker` | filtrer par nœud |
| `dotnetgigs.io/tier` | `frontend`, `backend`, `data` | filtrer par étage |

Exemples de requêtes KQL :

```
kubernetes.labels.app_kubernetes_io/component : "jobs-api"
level : ("ERROR" or "CRITICAL")
kubernetes.namespace_name : "dotnetgigs" and level : "ERROR"
log : "*500*"
```

Vérification en ligne de commande que les logs arrivent bien :

```powershell
kubectl -n logging exec dotnetgigs-logs-master-0 -c elasticsearch -- `
  curl -s "http://localhost:9200/_cat/indices/dotnetgigs*?v&h=index,docs.count,store.size"
```

Répartition par composant et par niveau :

```powershell
kubectl -n logging exec dotnetgigs-logs-master-0 -c elasticsearch -- `
  curl -s "localhost:9200/dotnetgigs-*/_search?size=0" -H "Content-Type: application/json" `
  -d '{\"query\":{\"term\":{\"kubernetes.namespace_name.keyword\":\"dotnetgigs\"}},
       \"aggs\":{\"svc\":{\"terms\":{\"field\":\"kubernetes.container_name.keyword\",\"size\":15},
       \"aggs\":{\"lvl\":{\"terms\":{\"field\":\"level.keyword\",\"size\":6}}}}}}'
```

> **Aucun volume absolu n'est indiqué ici volontairement.** Les sondes de préparation
> interrogent `/api/jobs` et `/` en permanence, et chaque requête produit une dizaine de
> lignes de log ASP.NET : le nombre de documents croît donc linéairement avec la durée de
> vie du cluster, sans rapport avec un trafic utilisateur. Un relevé mesuré après 27 h
> donnait 207 728 documents pour `web`, contre quelques milliers sur un cluster d'une
> heure. Pour une présentation, utiliser une capture horodatée de sa propre exécution,
> ou des proportions, jamais un total absolu.

---

## 8. Décisions techniques

### Modifications apportées au code fourni

L'énoncé autorise les modifications **de configuration**. Trois ont été nécessaires :

| Fichier | Modification | Raison |
|---|---|---|
| [Database/Dockerfile](appscore/Database/Dockerfile) | suppression de `ENV SA_PASSWORD` | un mot de passe codé dans l'image est lisible par `docker history`, et rendait le Secret Kubernetes purement décoratif |
| [Database/SqlCmdStartup.sh](appscore/Database/SqlCmdStartup.sh) | lecture de `$SA_PASSWORD`, attente active, seed idempotent | le `sleep 25` fixe échouait sur machine chargée ; sans idempotence, un redémarrage de pod rejouait les `CREATE DATABASE` et échouait |
| [docker-compose.yml](appscore/docker-compose.yml) | healthchecks et `depends_on: condition: service_healthy` | voir ci-dessous |

Le code applicatif C# n'a **pas** été modifié.

### Le bug de démarrage de `identity.api`

Dans le `docker-compose.yml` d'origine, `identity.api` **meurt au premier démarrage**
(code de sortie 139). Il ouvre sa connexion RabbitMQ dès
[Startup.cs:97](appscore/Services/Identity.Api/Startup.cs#L97) et plante si le broker
n'est pas encore prêt. Comme c'était le seul service sans `restart: always`, il restait
définitivement à terre.

C'est une bonne illustration de ce qu'apporte Kubernetes :

- `restartPolicy: Always` le relance automatiquement ;
- la **sonde de préparation** de `rabbitmq` utilise
  `rabbitmq-diagnostics check_port_connectivity`, qui vérifie que le port AMQP accepte
  réellement des connexions — un simple `ping` ne le garantit pas.

Le `docker-compose.yml` a été corrigé par des healthchecks pour obtenir le même
comportement en local.

### Le HPA n'est pas sur `web`, et c'est volontaire

L'énoncé impose une demande CPU de **4m** pour `web`. Or une mesure sur le cluster
montre qu'un pod `web` consomme déjà **~3m au repos**, soit **75 % d'utilisation**.
Avec une cible à 70 %, le HPA de `web` resterait en permanence à `maxReplicas`, sans
aucun rapport avec la charge réelle.

Plutôt que de modifier une valeur imposée, le HPA de démonstration est placé sur
`jobs-api` (demande de 500m, 0 % au repos). La démonstration reste de bout en bout :
`web` appelle `jobs-api` à chaque affichage de la page d'accueil, donc une montée en
charge sur l'URL publique sollicite bien le service surveillé.

Pour activer malgré tout celui de `web` :
`--set microservices.web.hpa.enabled=true`.

### Noms de Services non préfixés

Les Services portent les noms nus (`web`, `jobs-api`…) et non `<release>-<service>`,
car les applications résolvent leurs dépendances par nom DNS. Conséquence assumée :
**une seule release par namespace** — ce qui est de toute façon la bonne pratique pour
isoler des environnements.

### Choix de versions

| Composant | Choix | Raison |
|---|---|---|
| Elasticsearch / Kibana | **7.17.28** | le chart 8.x impose `ELASTIC_PASSWORD` dans sa sonde et injecte `cluster.initial_master_nodes`, incompatible avec `discovery.type: single-node`. La branche 7.17 fonctionne nativement en HTTP sans authentification. L'image **7.17.3** par défaut est inutilisable : son JDK ne lit pas les cgroups v2 (utilisés par WSL2) et la JVM plante au démarrage. |
| Collecteur de logs | **Fluent Bit** | ~40 Mio par nœud, contre 200–500 Mio pour Fluentd et davantage pour Logstash |
| Supervision | **Prometheus + Grafana** | l'énoncé demande un affichage « dans un Prometheus », satisfait par le serveur seul ; Grafana est un complément assumé (voir ci-dessous) |
| Chart Grafana | **`grafana-community/grafana` 15.0.0** | le chart historique `grafana/grafana` est marqué `deprecated: true` depuis sa version 10.5.x ; le chart maintenu est publié par la communauté |
| CNI (kind) | **Calico** | kindnet n'applique pas les NetworkPolicy |

### Grafana en complément de Prometheus, et non à sa place

L'énoncé demande que les données soient affichées « dans un Prometheus » : le serveur
Prometheus seul satisfait l'exigence, et c'est pourquoi il reste la source de vérité du
projet. Grafana n'est donc pas une obligation, mais un complément utile :
l'interface de Prometheus affiche **une requête à la fois**, alors qu'un tableau de bord
montre d'un seul coup l'état de la plateforme. Pour une soutenance de 20 minutes, c'est
la différence entre saisir sept requêtes PromQL et ouvrir un onglet.

Le coût est connu et accepté : environ **446 Mio** de mémoire sur le nœud `data`.
Sur une machine contrainte, `deploy-observability.ps1 -SkipGrafana` installe Prometheus
seul sans rien casser — l'exigence de l'énoncé reste couverte.

### Sécurité

- **HTTPS obligatoire** depuis l'extérieur, certificat auto-signé avec SAN
  (les navigateurs et `curl` rejettent un certificat sans SAN depuis 2017).
- **Secrets Kubernetes** : le mot de passe SQL et les chaînes de connexion complètes.
  Kubernetes ne sait pas interpoler un Secret au milieu d'une variable
  d'environnement — une variable vient soit entièrement d'un littéral, soit
  entièrement d'une clé de Secret. Les chaînes sont donc assemblées dans le template,
  et le mot de passe n'apparaît jamais dans un manifeste de Deployment.
- **Capabilities Linux toutes retirées** (`drop: ALL`), escalade de privilèges
  interdite.
- **Redis et RabbitMQ en non-root** avec `fsGroup`. C'est une conséquence directe du
  point précédent : sans `CAP_CHOWN`, leurs entrypoints échouent à chowner leur
  répertoire de données (`Operation not permitted`) et les pods bouclent en
  `CrashLoopBackOff`. En démarrant sous l'UID applicatif, l'entrypoint saute le chown,
  et `fsGroup` fait ajuster le volume par le kubelet avant le démarrage du conteneur.
- **NetworkPolicy** : refus par défaut en entrée, puis ouverture flux par flux.
- **RBAC** de moindre privilège, avec jeton d'API refusé aux services qui n'en ont pas
  besoin.

---

## 9. Structure du dépôt

```
projetk8s/
├── README.md                     # ce document
├── AUTHORS.TXT                   # membres du groupe et responsabilités
├── projet.md                     # énoncé
│
├── appscore/                     # code applicatif fourni
│   ├── docker-compose.yml        # référence des liaisons, corrigé
│   ├── Database/                 # image SQL Server + scripts de seed
│   ├── Foundation/               # bibliothèques partagées
│   ├── Services/                 # jobs.api, applicants.api, identity.api
│   └── Web/                      # application MVC
│
├── charts/dotnetgigs/            # chart Helm complet (30 ressources, 34 sur AKS)
│
├── infra/
│   ├── kind/kind-cluster.yaml    # cluster local 3 nœuds, Calico, métriques CP
│   ├── bootstrap/                # patch metrics-server pour kind
│   ├── monitoring/               # values Prometheus et Grafana
│   │                             # + tableau de bord Grafana (JSON)
│   └── logging/                  # values Elasticsearch, Kibana, Fluent Bit
│                                 # + objets Kibana exportés (NDJSON)
│
├── scripts/
│   ├── bootstrap-cluster.ps1     # Calico + ingress-nginx + metrics-server
│   ├── build-images.ps1          # construction des 5 images
│   ├── load-images-kind.ps1      # injection des images dans kind
│   ├── push-images.ps1           # envoi vers le dépôt privé
│   ├── create-pull-secret.ps1    # secret de tirage d'images
│   ├── generate-tls-cert.ps1     # certificat auto-signé + Secret TLS
│   ├── deploy-observability.ps1  # Prometheus + Grafana + EFK
│   ├── setup-kibana-dashboards.ps1
│   └── load-test.ps1             # démonstration du HPA
│
└── docs/
    ├── architecture.svg          # schéma d'architecture (source vectorielle)
    ├── architecture.png          # même schéma en 1770 px
    ├── conformite-enonce.md            # audit exigence par exigence de projet.md
    ├── questionnaire-comprehension.md  # questions/réponses sur tout le projet
    ├── questionnaire-soutenance.md     # questions de jury + preuves à montrer
    └── revue-presentation-pptx.md      # vérification du PowerPoint contre ce dépôt
```

Régénérer le PNG après modification du SVG (aucun outil à installer) :

```powershell
docker run --rm -v "${PWD}/docs:/work" -w /work alpine:3.21 sh -c `
  "apk add --no-cache rsvg-convert ttf-dejavu >/dev/null && rsvg-convert -w 1770 -o architecture.png architecture.svg"
```

Sans Docker (ou s'il n'est pas démarré), Microsoft Edge en mode headless rend le même
schéma, avec l'avantage de disposer de la police Segoe UI du document :

```powershell
& "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe" --headless=new `
  --disable-gpu --hide-scrollbars --force-device-scale-factor=1.5 --window-size=1180,940 `
  --screenshot="$PWD\docs\architecture.png" "file:///$($PWD -replace '\\','/')/docs/architecture.svg"
```

---

## 10. Dépannage

### Les pods restent en `ImagePullBackOff`

Sur **kind** : les images n'ont pas été injectées dans les nœuds. Le cluster utilise son
propre containerd, indépendant du daemon Docker.

```powershell
.\scripts\load-images-kind.ps1
kubectl -n dotnetgigs rollout restart deployment statefulset
```

Sur **AKS** avec un dépôt privé : le secret de tirage manque ou est incorrect.

```powershell
.\scripts\create-pull-secret.ps1 -Username VOTRE_COMPTE -Context VOTRE_CONTEXTE
```

### Un nœud passe `NotReady`, tous les pods se concentrent sur un seul nœud

Vérifier la cause exacte :

```powershell
kubectl describe node <NOEUD> | Select-String "Ready|runtime"
```

Si le message est **`container runtime is down`**, le containerd du nœud s'est bloqué.
Cela arrive notamment après un `kind load docker-image` interrompu sur une image
multi-plateforme. Redémarrage :

```powershell
docker exec <NOEUD> systemctl restart containerd
```

### `kind load docker-image` échoue : `content digest ... not found`

L'image est multi-architecture, et `kind load` l'importe avec `--all-platforms` alors que
Docker ne conserve localement que les blobs de la plateforme courante. Forcer une image
mono-plateforme :

```powershell
docker pull --platform linux/amd64 redis:7-alpine
```

Par défaut, le script laisse le kubelet tirer les images publiques depuis Docker Hub,
ce qui évite complètement le problème.

### Le HPA affiche `<unknown>`

metrics-server n'est pas opérationnel. Sur kind, l'option `--kubelet-insecure-tls` est
indispensable (certificats kubelet auto-signés par nœud) :

```powershell
kubectl -n kube-system patch deployment metrics-server `
  --patch-file infra/bootstrap/metrics-server-kind-patch.yaml
kubectl top nodes   # doit répondre
```

### Le test de charge tourne mais le HPA ne bouge pas

Deux pièges rencontrés, tous deux **silencieux** :

1. **Cible en HTTP.** L'annotation `force-ssl-redirect` fait répondre **308** à toute
   requête HTTP, *sans jamais contacter le backend*. Le générateur consomme du CPU, mais
   l'application reste à 0 %. La cible doit être en `https://`.
2. **En-tête `Host` passé via `-H`.** En Go, le champ `Host` d'une requête ne se définit
   pas par la table des en-têtes : `hey -H "Host: ..."` est **ignoré**, la requête part
   avec le nom DNS de l'URL, et l'ingress répond 404 à tout. Il faut l'option dédiée
   `-host`.

Vérifier que le trafic atteint réellement l'application :

```powershell
kubectl -n ingress-nginx logs deploy/ingress-nginx-controller --tail=5
# les codes doivent être 200, pas 308 ni 404
```

### Les NetworkPolicy ne bloquent rien

Le CNI ne les implémente pas. Sur kind, le cluster doit être créé avec
`disableDefaultCNI: true` puis recevoir Calico ; sur AKS, le cluster doit être créé avec
`--network-policy calico`.

```powershell
kubectl -n kube-system get pods | Select-String calico   # doit lister calico-node
```

### Elasticsearch boucle en `CrashLoopBackOff`

Message `Cannot invoke "jdk.internal.platform.CgroupInfo.getMountPoint()"` : le JDK de
l'image ne lit pas les cgroups v2. Épingler une image 7.17 récente
(`imageTag: "7.17.28"` dans
[infra/logging/elasticsearch-values.yaml](infra/logging/elasticsearch-values.yaml)).

Vérifier aussi `vm.max_map_count` (doit valoir au moins 262144) :

```powershell
docker exec dotnetgigs-worker2 sysctl vm.max_map_count
```

### Grafana démarre mais le tableau de bord est absent

Le conteneur annexe ne charge que les ConfigMap **étiquetées** et situées dans le
namespace qu'il surveille (`monitoring`). Vérifier dans cet ordre :

```powershell
kubectl -n monitoring get configmap -l grafana_dashboard=1      # doit lister grafana-dashboard-dotnetgigs
kubectl -n monitoring logs deploy/grafana -c grafana-sc-dashboard --tail=30
```

Si la ConfigMap existe sans l'étiquette, l'ajouter suffit — aucun redémarrage n'est
nécessaire, le conteneur annexe surveille l'API en continu :

```powershell
kubectl -n monitoring label configmap grafana-dashboard-dotnetgigs grafana_dashboard=1 --overwrite
```

### Les panneaux Grafana affichent « No data »

Trois causes, par ordre de fréquence :

1. **Le mauvais namespace est sélectionné.** La variable `Namespace` en haut du tableau
   de bord doit valoir `dotnetgigs`.
2. **La source de données ne répond pas.** Vérifier que Prometheus est joignable depuis
   le pod Grafana :
   ```powershell
   kubectl -n monitoring exec deploy/grafana -c grafana -- `
     wget -qO- http://prometheus-server.monitoring.svc.cluster.local/-/healthy
   ```
3. **Les panneaux du plan de contrôle sont vides sur AKS.** C'est attendu : le plan de
   contrôle est opéré par Azure et n'expose pas ses métriques (voir la section
   Prometheus).

### Aucun log applicatif dans Kibana

Trois causes possibles, par ordre de fréquence :

1. **Fluent Bit lit en fin de fichier.** Les lignes écrites *avant* son installation ne
   sont pas reprises. Générer du trafic sur l'application.
2. **Les applications sont muettes.** Les `appsettings.json` livrés fixent le niveau à
   `Warning`. Le chart le passe à `Information` via `logLevel` dans les values.
3. **Niveau toujours `INFO` alors que des erreurs existent.** ASP.NET Core colore le
   niveau avec des séquences d'échappement ANSI : la ligne réelle est
   `\x1b[41m\x1b[30mfail\x1b[39m...: Logger[0]`. Le parseur de Fluent Bit doit les
   absorber (c'est le cas dans ce dépôt). Noter que
   `Logging__Console__DisableColors` est **inopérant** en ASP.NET Core 2.1 : la liaison
   des options de fournisseur depuis la configuration n'existe qu'à partir de
   .NET Core 3.0.

### Le premier démarrage est très long

Normal. SQL Server crée ses deux bases, et les sondes de démarrage de `jobs-api` et
`applicants-api` interrogent réellement la base (jusqu'à 5 minutes de marge). Suivre :

```powershell
kubectl -n dotnetgigs logs sql-data-0 | Select-String "\[seed\]"
kubectl -n dotnetgigs get pods -w
```

### Tout réinitialiser

```powershell
helm --kube-context kind-dotnetgigs uninstall dotnetgigs -n dotnetgigs
kubectl --context kind-dotnetgigs -n dotnetgigs delete pvc --all   # efface les données
kind delete cluster --name dotnetgigs                              # supprime le cluster
```
