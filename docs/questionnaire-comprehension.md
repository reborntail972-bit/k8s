# Questionnaire de compréhension — DotNetGigs sur Kubernetes

But : vérifier que **chaque membre du groupe** comprend l'ensemble du projet, et pas
seulement son lot de travail. L'énoncé exige que chacun consacre au moins 50 % de son
travail à du technique, et le jury peut interroger n'importe qui sur n'importe quelle
partie.

Mode d'emploi : répondre d'abord sans regarder, puis comparer. Les réponses renvoient
au fichier qui fait foi dans le dépôt.

Sommaire : [A. Application](#a--application-et-dépendances) · [B. Conteneurs](#b--conteneurisation-et-images) ·
[C. Cluster](#c--cluster-et-déploiement) · [D. Réseau](#d--réseau-services-et-exposition) ·
[E. Ressources & HA](#e--ressources-affinité-haute-disponibilité) · [F. Scalabilité](#f--scalabilité-hpa) ·
[G. Santé & métriques](#g--bilan-de-santé-sondes-et-métriques) · [H. Logs](#h--logs-centralisés-efk) ·
[I. Sécurité](#i--sécurité) · [J. Helm](#j--helm-et-automatisation) · [K. Transverse](#k--questions-transverses)

---

## A — Application et dépendances

**A1. Quels sont les composants de la plateforme et à quoi sert chacun ?**
Quatre applications .NET Core 2.1 et trois briques d'infrastructure :
`web` (ASP.NET Core MVC, l'interface utilisateur), `jobs-api` (offres d'emploi),
`applicants-api` (candidats), `identity-api` (authentification / utilisateurs),
`sql-data` (SQL Server 2017, deux bases), `user-data` (Redis, sessions/utilisateurs
d'identity), `rabbitmq` (bus de messages entre API).

**A2. Qui appelle qui, et avec quel protocole ?**

| Appelant | Appelé | Protocole |
|---|---|---|
| `web` | `jobs-api` | HTTP |
| `web` | `identity-api` | HTTP |
| `jobs-api` | `applicants-api` | AMQP via RabbitMQ (MassTransit) |
| `jobs-api`, `applicants-api` | `sql-data` | TDS 1433 |
| `identity-api` | `user-data` (Redis) | 6379 |

**A3. L'énoncé dit que `web` consomme `applicants.api`. Pourquoi ce n'est pas le cas
dans notre déploiement ?**
Parce que le code dit le contraire. `Web/Services/` ne connaît que `IdentityApiUrl` et
`JobsApiUrl` : il n'existe aucun client HTTP vers `applicants-api`. La relation existe,
mais elle est **asynchrone** : lors d'une candidature, `jobs-api` publie un événement
sur RabbitMQ ([Jobs.Api/Startup.cs:38](../appscore/Services/Jobs.Api/Startup.cs#L38)) et
`applicants-api` le consomme. Conséquence assumée : la NetworkPolicy refuse
explicitement `web → applicants-api`.

**A4. Comment a-t-on établi cette cartographie ?**
Par lecture du `docker-compose.yml` fourni (variables d'environnement et liens) **puis
vérification dans le code C#** (`Startup.cs` de chaque service, `Web/Services/`). Le
compose donne les intentions, le code donne la réalité.

**A5. Pourquoi `applicants-api` n'a-t-il qu'un seul réplica et aucun flux HTTP entrant ?**
Il ne sert que de consommateur d'événements AMQP et d'accès base. Aucun appelant HTTP
interne, donc aucune règle d'Ingress ni d'autorisation réseau entrante. Son endpoint
`/api/applicants` existe toujours et sert de sonde.

**A6. Quel bug le code fourni contient-il au démarrage, et comment Kubernetes le
résout-il ?**
`identity-api` ouvre sa connexion RabbitMQ dès
[Identity.Api/Startup.cs:97](../appscore/Services/Identity.Api/Startup.cs#L97) et plante
(code 139) si le broker n'est pas prêt. En compose il était le seul service sans
`restart: always`, donc il restait définitivement à terre. Sous Kubernetes,
`restartPolicy: Always` le relance jusqu'à ce que RabbitMQ réponde, et la sonde de
préparation de RabbitMQ (`check_port_connectivity`) garantit que le port AMQP accepte
vraiment des connexions.

---

## B — Conteneurisation et images

**B1. Combien d'images construisons-nous, et lesquelles ne construisons-nous pas ?**
Cinq images construites : `web`, `jobs-api`, `applicants-api`, `identity-api`,
`sql-data`. Redis et RabbitMQ utilisent les images publiques officielles — les
reconstruire n'apporterait rien.

**B2. Quelles images de base, et pourquoi ?**
`mcr.microsoft.com/dotnet/core/aspnet:2.1-stretch-slim` pour les quatre applications
(runtime seul, pas le SDK : image plus petite et surface d'attaque réduite) et
`mcr.microsoft.com/mssql/server:2017-latest` pour la base.

**B3. Pourquoi avoir banni le tag `latest` ?**
Avec `latest`, Kubernetes force `imagePullPolicy: Always`, ce qui rend impossible
l'utilisation d'images chargées localement dans kind (le kubelet irait toujours chercher
sur le registre). Les images sont donc taguées `1.0.0`, avec
`imagePullPolicy: IfNotPresent`.

**B4. Quelles modifications ont été apportées au code fourni, et pourquoi
restent-elles « de la configuration » ?**
Trois, aucune dans le code C# :
1. [Database/Dockerfile](../appscore/Database/Dockerfile) — suppression de
   `ENV SA_PASSWORD` : un mot de passe gravé dans l'image est lisible par
   `docker history`, et rendait le Secret Kubernetes décoratif.
2. [Database/SqlCmdStartup.sh](../appscore/Database/SqlCmdStartup.sh) — lecture de
   `$SA_PASSWORD`, attente active du moteur au lieu d'un `sleep 25` fixe, et seed
   **idempotent** (sinon un redémarrage de pod rejouait les `CREATE DATABASE` et
   échouait).
3. [docker-compose.yml](../appscore/docker-compose.yml) — healthchecks et
   `depends_on: condition: service_healthy`.

**B5. Comment les images arrivent-elles dans le dépôt privé ?**
`docker login`, puis `build-images.ps1 -Registry docker.io/<compte>` et
`push-images.ps1 -Registry docker.io/<compte>`. Point de vigilance : sur Docker Hub, un
`push` crée le dépôt **public** ; il faut le basculer en privé depuis l'interface web
(Settings → Make private). Le script le rappelle.

**B6. Comment le cluster s'authentifie-t-il pour tirer des images privées ?**
Par un Secret de type `kubernetes.io/dockerconfigjson` créé par
[create-pull-secret.ps1](../scripts/create-pull-secret.ps1), référencé via
`global.imagePullSecrets`. Sur AKS avec un ACR attaché (`az aks update --attach-acr`),
ce secret est inutile : l'identité managée du cluster suffit.

**B7. Pourquoi faut-il `load-images-kind.ps1` en local ?**
Les nœuds kind sont des conteneurs avec **leur propre containerd**, indépendant du
daemon Docker de la machine. Une image présente dans Docker n'existe pas pour le
cluster : `kind load docker-image` l'y injecte. Sans ça : `ImagePullBackOff`.

---

## C — Cluster et déploiement

**C1. Quelle est la topologie du cluster local ?**
Trois nœuds kind ([infra/kind/kind-cluster.yaml](../infra/kind/kind-cluster.yaml)),
étiquetés pour l'affinité : `role=edge` (control-plane + ingress controller),
`role=apps` (microservices sans état), `role=data` (SQL Server, Redis, RabbitMQ).

**C2. Pourquoi `disableDefaultCNI: true` ?**
Pour remplacer kindnet par **Calico**. kindnet accepte les NetworkPolicy sans jamais
les appliquer : sans Calico, tout le cloisonnement réseau serait décoratif. Sur AKS,
l'équivalent est `--network-policy calico` à la création du cluster.

**C3. Pourquoi des `kubeadmConfigPatches` dans la configuration kind ?**
`kube-scheduler`, `kube-controller-manager` et etcd n'écoutent que sur `127.0.0.1` par
défaut : Prometheus, qui tourne dans un pod, ne pourrait pas les joindre. Les patches
les font écouter sur toutes les interfaces du nœud, ce qui rend collectables les
**métriques de travail du plan de contrôle** exigées par l'énoncé.

**C4. Que fait `bootstrap-cluster.ps1` et pourquoi est-ce séparé du chart ?**
Il installe les **prérequis du cluster** : Calico, ingress-nginx, metrics-server (avec
`--kubelet-insecure-tls` sur kind). L'énoncé interdit explicitement d'inclure un
contrôleur d'ingress dans le paquet Helm : ces composants appartiennent au cluster, pas
à l'application.

**C5. Quel est l'ordre complet de déploiement sur un cluster vierge ?**
1. créer le cluster (kind ou AKS) → 2. `bootstrap-cluster.ps1` → 3. construire/charger
ou pousser les images → 4. `generate-tls-cert.ps1` → 5. `helm upgrade --install` avec
les values de l'environnement → 6. `deploy-observability.ps1` (Prometheus + EFK) →
7. `setup-kibana-dashboards.ps1`.

**C6. Pourquoi le premier démarrage prend-il 5 à 10 minutes ?**
SQL Server doit démarrer puis créer et peupler deux bases. Les sondes de **démarrage**
de `jobs-api` et `applicants-api` interrogent réellement la base : elles échouent
jusqu'à ce que le seed soit fini, avec une marge généreuse (jusqu'à ~5 min) avant que
Kubernetes considère le conteneur en échec.

**C7. Quelles différences entre `values-kind.yaml` et `values-aks.yaml` ?**
L'hôte d'ingress (`dotnetgigs.localhost` vs `dotnetgigs.<IP>.nip.io`), le registre
d'images (local vs dépôt privé) et le dimensionnement/StorageClass. Le chart et les
templates sont identiques : seul l'environnement change, ce qui est précisément
l'intérêt de Helm.

**C8. Pourquoi `nip.io` sur AKS ?**
`<n'importe quoi>.<IP>.nip.io` résout automatiquement vers cette IP : on obtient un nom
d'hôte réel pour l'Ingress et le certificat sans acheter de domaine.

---

## D — Réseau, Services et exposition

**D1. Quel est le seul composant exposé à l'extérieur, et par quel chemin ?**
`web` uniquement : Internet → ingress-nginx (namespace `ingress-nginx`, port hôte
8443 en local / 443 sur AKS) → Service `web` (ClusterIP) → pods `web:80`. Tous les
autres Services sont en `ClusterIP` et n'ont aucune règle d'Ingress.

**D2. Pourquoi les Services ont-ils dû être renommés ?**
Un nom de Service Kubernetes suit la RFC 1035 et **ne peut pas contenir de point** :
`jobs.api` devient `jobs-api`, `sql.data` → `sql-data`, etc. Les variables
d'environnement des applications sont surchargées en conséquence dans le chart, puisque
les apps résolvent leurs dépendances par nom DNS.

**D3. Comment un pod `web` trouve-t-il `jobs-api` ?**
Par le DNS du cluster (CoreDNS) : le Service `jobs-api` du namespace `dotnetgigs` est
résolu via `jobs-api` ou `jobs-api.dotnetgigs.svc.cluster.local`. L'URL est injectée
par variable d'environnement (`JobsApiUrl`).

**D4. Pourquoi les Services ne sont-ils pas préfixés par le nom de la release ?**
Parce que les applications attendent des noms DNS fixes. Conséquence assumée : **une
seule release par namespace** — ce qui est de toute façon la bonne manière d'isoler des
environnements.

**D5. Quelles sont les NetworkPolicy en place ?**
([templates/networkpolicies.yaml](../charts/dotnetgigs/templates/networkpolicies.yaml))
1. `default-deny-ingress` : refus par défaut de tout trafic entrant dans le namespace.
2. `web` joignable uniquement depuis le namespace `ingress-nginx`, port 80.
3. `jobs-api` et `identity-api` joignables uniquement depuis `web`, port 80.
4. `sql-data` joignable uniquement depuis `jobs-api` et `applicants-api`, port 1433.
5. `user-data` joignable uniquement depuis `identity-api`, port 6379.
6. `rabbitmq` joignable uniquement depuis les trois API, port 5672 (le port 15672 de
   management n'est ouvert à personne).
7. `allow-monitoring` : les namespaces `monitoring` et `logging` peuvent joindre tous
   les pods, sinon la supervision tomberait avec le refus par défaut.

**D6. Pourquoi ne restreint-on que l'entrée (`Ingress`) et pas la sortie (`Egress`) ?**
Restreindre l'egress imposerait d'autoriser explicitement kube-dns et chaque flux
sortant ; une erreur casse silencieusement toute la résolution DNS. Le gain de sécurité
était faible au regard du risque dans le cadre du projet — c'est un choix documenté, pas
un oubli.

**D7. Comment prouve-t-on qu'une NetworkPolicy bloque vraiment ?**
Un flux refusé par Calico n'est pas rejeté activement : les paquets sont ignorés, donc
le test **expire** (code de retour 124).

```powershell
# DOIT échouer
kubectl -n dotnetgigs exec deploy/web -- timeout 5 bash -c "</dev/tcp/sql-data/1433"
# DOIT réussir
kubectl -n dotnetgigs exec deploy/jobs-api -- timeout 5 bash -c "</dev/tcp/sql-data/1433"
```

**D8. Pourquoi les sondes continuent-elles de fonctionner malgré le refus par défaut ?**
Les sondes sont émises par le **kubelet du nœud**, pas par un pod. Calico laisse passer
le trafic venant du nœud vers ses pods locaux.

---

## E — Ressources, affinité, haute disponibilité

**E1. Quelles demandes et limites sont déclarées ?**

| Composant | Demandes (CPU / Mém) | Limites |
|---|---|---|
| `web` | 4m / 900Mi | 1 / 2000Mi |
| `jobs-api` | 500m / 500Mi | 1 / 1500Mi |
| `applicants-api` | 500m / 500Mi | 1 / 1500Mi |
| `identity-api` | 500m / 500Mi | 1 / 1500Mi |
| `user-data` | 4m / 500Mi | 500m / 1Gi |
| `sql-data` | 500m / 2Gi | 1500m / 3Gi |
| `rabbitmq` | 100m / 300Mi | 500m / 1Gi |

Les valeurs des cinq composants listés par l'énoncé sont respectées à l'identique. Un
`ephemeral-storage` est déclaré en plus, l'énoncé demandant aussi une limite de disque.

**E2. Quelle est la différence entre `requests` et `limits` ?**
`requests` sert à l'**ordonnancement** : le scheduler réserve cette quantité sur un nœud
et c'est la base de calcul du HPA. `limits` est le **plafond d'exécution** : dépasser la
limite mémoire déclenche un OOMKill, dépasser la limite CPU provoque un throttling (le
processus est ralenti, pas tué).

**E3. Quels sont les trois mécanismes d'affinité utilisés ?**
- `podAffinity` — co-localiser les pods qui échangent beaucoup : `web` ↔ `jobs-api` /
  `applicants-api`, les API ↔ `sql-data`, `identity-api` ↔ `user-data`. Le trafic reste
  intra-nœud, donc plus rapide.
- `nodeAffinity` — microservices vers `role=apps`, composants avec état vers `role=data`.
- `podAntiAffinity` — les réplicas d'un même service se répartissent sur des nœuds
  différents (disponibilité).

**E4. Pourquoi toutes les règles sont-elles « préférées » et non « obligatoires » ?**
Sur trois nœuds, des règles obligatoires se contrediraient : `web` veut être avec
`jobs-api`, qui veut être avec `sql-data`, lui-même épinglé sur le nœud `data`. Le
scheduler ne trouverait aucun placement valide et les pods resteraient en `Pending`.
Les poids (`colocate: 80`, `spread: 50`, `nodeRole: 30`) hiérarchisent les préférences
sans jamais bloquer l'ordonnancement.

**E5. Comment les pods redémarrent-ils automatiquement ?**
Par `restartPolicy: Always`, valeur par défaut des pods gérés par un Deployment ou un
StatefulSet : le kubelet relance le conteneur (avec un back-off exponentiel), et si le
pod entier disparaît, le contrôleur de Deployment en recrée un.

**E6. Pourquoi `sql-data`, `user-data` et `rabbitmq` sont-ils des StatefulSet et pas des
Deployment ?**
Ils ont un état sur disque. Un StatefulSet donne une identité stable (`sql-data-0`) et
un PVC dédié par réplica via `volumeClaimTemplates`, avec un ordre de démarrage et
d'arrêt déterministe — ce qu'un Deployment ne garantit pas.

**E7. À quoi sert le PodDisruptionBudget ?**
Il garantit `minAvailable: 1` lors des perturbations **volontaires** (drain d'un nœud,
mise à jour) : Kubernetes refuse d'évincer le dernier pod disponible d'un service. Il ne
protège pas d'une panne brutale, qui relève de l'anti-affinité et des réplicas.

---

## F — Scalabilité (HPA)

**F1. Sur quel service le HPA est-il activé, avec quels paramètres ?**
`jobs-api` : `minReplicas: 2`, `maxReplicas: 5`, cible **70 % d'utilisation CPU**
(`autoscaling/v2`, [templates/hpa.yaml](../charts/dotnetgigs/templates/hpa.yaml)). Les
HPA de `web`, `identity-api` et `applicants-api` sont présents dans les values mais
désactivés.

**F2. Pourquoi pas sur `web`, alors que l'énoncé le suggère en premier ?**
Parce que l'énoncé impose aussi une demande CPU de **4m** pour `web`, alors qu'un pod
`web` consomme déjà ~3m au repos, soit ~75 % d'utilisation. Avec une cible à 70 %, le
HPA de `web` resterait en permanence à `maxReplicas`, sans aucun rapport avec la charge.
Plutôt que de modifier une valeur imposée, le HPA de démonstration est placé sur
`jobs-api` (500m de demande, ~0 % au repos). La démonstration reste de bout en bout :
`web` appelle `jobs-api` à chaque affichage de la page d'accueil. On peut l'activer sur
`web` avec `--set microservices.web.hpa.enabled=true`.

**F3. Comment le HPA calcule-t-il son pourcentage ?**
Consommation CPU réelle (fournie par **metrics-server**) divisée par la **demande** CPU
du conteneur, moyennée sur les pods prêts. D'où l'importance d'une `requests.cpu`
réaliste : c'est le dénominateur.

**F4. Que signifie le `behavior` configuré ?**
Montée **réactive** (`stabilizationWindowSeconds: 0`, jusqu'à +100 % ou +2 pods par
15 s) pour que la démonstration soit visible ; descente **amortie** sur 300 s, 1 pod par
minute, pour éviter un effet de yo-yo sur une charge irrégulière.

**F5. Qu'avons-nous mesuré ?**

| Temps | CPU | Réplicas `jobs-api` |
|---|---|---|
| t+40 s | 89 % / 70 % | 2 → 3 |
| t+120 s | 70 % / 70 % | 3 |
| t+280 s | 79 % / 70 % | 3 → 4 |
| t+400 s | 56 % / 70 % | 4 (stabilisé) |

**F6. Deux pièges ont rendu le test de charge inopérant au début. Lesquels ?**
1. **Cible en HTTP** : l'annotation `force-ssl-redirect` répond 308 sans jamais
   contacter le backend. Le générateur chauffe, l'application reste à 0 %. Il faut
   viser `https://`.
2. **En-tête `Host` via `-H`** : en Go, le champ `Host` d'une requête ne se définit pas
   par la table des en-têtes. `hey -H "Host: ..."` est ignoré, l'ingress répond 404 à
   tout. Il faut l'option dédiée `-host`.
Contrôle : `kubectl -n ingress-nginx logs deploy/ingress-nginx-controller --tail=5` doit
montrer des **200**, pas des 308 ni des 404.

**F7. Si `TARGETS` affiche `<unknown>` ?**
metrics-server est absent ou mal configuré. Sur kind, `--kubelet-insecure-tls` est
indispensable (certificats kubelet auto-signés par nœud) ; le patch est dans
[infra/bootstrap/metrics-server-kind-patch.yaml](../infra/bootstrap/metrics-server-kind-patch.yaml).

---

## G — Bilan de santé : sondes et métriques

**G1. Quelles sont les trois sondes et à quoi sert chacune ?**
- **startupProbe** (démarrage) : laisse le temps au conteneur de démarrer ; tant qu'elle
  n'a pas réussi, les deux autres sont suspendues. Elle évite qu'une application lente
  soit tuée par la sonde de vivacité.
- **readinessProbe** (préparation) : décide si le pod reçoit du trafic, c'est-à-dire
  s'il est dans les endpoints du Service. Un échec **retire** le pod du Service sans le
  tuer.
- **livenessProbe** (vivacité) : décide si le conteneur est vivant. Un échec provoque un
  **redémarrage**.

**G2. Quelles sondes concrètement par composant ?**

| Composant | Démarrage | Préparation | Vivacité |
|---|---|---|---|
| `web` | `GET /` | `GET /` | TCP 80 |
| `jobs-api` | `GET /api/jobs` | `GET /api/jobs` | TCP 80 |
| `applicants-api` | `GET /api/applicants` | `GET /api/applicants` | TCP 80 |
| `identity-api` | `GET /api/users/applicationcount/k8s-probe` | idem | TCP 80 |
| `sql-data` | `sqlcmd` : les 2 bases existent | idem | TCP 1433 |
| `user-data` | — | `redis-cli ping` | `redis-cli ping` |
| `rabbitmq` | `rabbitmq-diagnostics ping` | `check_port_connectivity` | `ping` |

**G3. Pourquoi les sondes de vivacité sont-elles de simples tests TCP ?**
Volontairement. Si une dépendance en aval ralentit, une sonde de vivacité HTTP tuerait
un pod `web` qui fonctionne parfaitement, amplifiant la panne. La sonde de
**préparation** suffit à le retirer du Service le temps que ça passe.

**G4. Pourquoi la sonde de `jobs-api` interroge-t-elle réellement la base ?**
Pour que « prêt » signifie « capable de servir ». Un pod qui répond mais ne peut pas
joindre SQL Server renverrait des 500 aux utilisateurs : il ne doit pas entrer dans le
Service.

**G5. Quelles catégories de métriques sont collectées, et par quoi ?**
18 cibles Prometheus :
- état du cluster → **kube-state-metrics**
- ressources des nœuds → **node-exporter** (×3)
- ressources des pods → **cadvisor** (×3, intégré au kubelet)
- travail du plan de contrôle → **apiserver, kube-scheduler, kube-controller-manager,
  etcd**

**G6. Quelle est la différence entre metrics-server et kube-state-metrics ?**
`metrics-server` fournit la **consommation** CPU/mémoire en temps réel (il alimente
`kubectl top` et le HPA). `kube-state-metrics` expose l'**état des objets** Kubernetes
(réplicas souhaités/disponibles, redémarrages, pods en attente, état des PVC). Ce ne
sont pas des substituts : l'énoncé demande les deux.

**G7. Trois requêtes PromQL de démonstration ?**
```promql
kube_deployment_status_replicas{namespace="dotnetgigs"}
kube_pod_container_status_restarts_total{namespace="dotnetgigs"}
sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="dotnetgigs"}[5m]))
```
Et pour le plan de contrôle : `scheduler_schedule_attempts_total`,
`workqueue_adds_total`, `etcd_server_has_leader`.

**G8. Prometheus suffisait à l'énoncé : pourquoi avoir ajouté Grafana ?**
L'énoncé demande un affichage « dans un Prometheus », et le serveur Prometheus seul
satisfait l'exigence — il reste la source de vérité. Grafana est un **complément**
assumé : l'interface de Prometheus affiche une requête à la fois, un tableau de bord
montre d'un seul coup l'état de la plateforme (pods prêts, redémarrages, CPU/mémoire par
pod, HPA, nœuds, plan de contrôle). Pour une soutenance de 20 minutes, c'est la
différence entre saisir sept requêtes PromQL et ouvrir un onglet. Coût connu et
accepté : ~300 Mio de mémoire ; `deploy-observability.ps1 -SkipGrafana` permet de s'en
passer sur une machine contrainte.

**G9. Qu'y a-t-il dans le tableau de bord, et où est-il stocké ?**
Cinq blocs : état de la plateforme (pods prêts/souhaités, redémarrages, réplicas du HPA,
CPU et mémoire du namespace) · ressources par pod · consommation en % de la **demande**
CPU et de la **limite** mémoire · disponibilité et autoscaling (réplicas courants / min /
max du HPA, redémarrages par conteneur) · nœuds et plan de contrôle. Il est versionné
dans le dépôt
([infra/monitoring/grafana-dashboard-dotnetgigs.json](../infra/monitoring/grafana-dashboard-dotnetgigs.json))
et transformé en ConfigMap étiquetée `grafana_dashboard=1` par le script de déploiement.

**G10. Pourquoi Grafana n'a-t-il aucun volume persistant ?**
Parce que la source de données et le tableau de bord sont **provisionnés au démarrage
depuis le dépôt** : un cluster vierge retrouve exactement la même vue, sans sauvegarde à
restaurer. C'est la même logique que le chart Helm de l'application — la configuration
est du code. Contrepartie assumée : un panneau créé à la main dans l'interface est perdu
au redémarrage du pod ; pour le conserver, il faut l'exporter en JSON et le versionner.

**G11. Comment le tableau de bord arrive-t-il dans Grafana ?**
Par un **conteneur annexe** (sidecar) du pod Grafana, qui surveille en continu les
ConfigMap du namespace `monitoring` portant l'étiquette `grafana_dashboard=1` et dépose
leur contenu dans Grafana, sans redémarrage. Ses droits sont limités au namespace
(`rbac.namespaced: true` → Role + RoleBinding, aucun ClusterRole), dans le même esprit
de moindre privilège que le RBAC de l'application.

**G12. Pourquoi le chart Grafana vient-il du dépôt `grafana-community` ?**
Parce que le chart historique `grafana/grafana` est marqué `deprecated: true` depuis sa
version 10.5.x. Le chart maintenu est `grafana-community/grafana`
(`https://grafana-community.github.io/helm-charts`), épinglé en **15.0.0** (Grafana
13.4.0) dans `deploy-observability.ps1`.

---

## H — Logs centralisés (EFK)

**H1. EFK ou ELK, et pourquoi ?**
**EFK** : Elasticsearch, **Fluent Bit**, Kibana. Fluent Bit consomme ~40 Mio par nœud,
contre 200–500 Mio pour Fluentd et davantage pour Logstash. Sur un cluster local, c'est
décisif.

**H2. Comment les logs voyagent-ils du conteneur à Kibana ?**
L'application écrit sur **stdout** → le runtime écrit dans
`/var/log/containers/*.log` sur le nœud → **Fluent Bit**, déployé en **DaemonSet** (un
pod par nœud), lit ces fichiers, parse la ligne, enrichit avec les métadonnées
Kubernetes (namespace, pod, étiquettes) → indexe dans **Elasticsearch** (index
`dotnetgigs-*`) → **Kibana** interroge et affiche.

**H3. Pourquoi un DaemonSet plutôt qu'un Deployment ?**
Parce que les fichiers de logs sont **locaux à chaque nœud** : il faut exactement un
collecteur par nœud, y compris sur les nœuds ajoutés après coup.

**H4. Quels objets Kibana livrons-nous, et où sont-ils versionnés ?**
Dans [infra/logging/kibana-saved-objects.ndjson](../infra/logging/kibana-saved-objects.ndjson) :
une vue de données `dotnetgigs-*`, le tableau de bord **DotNetGigs - Logs applicatifs**
(volume par service, répartition par niveau, flux, erreurs), la recherche **Logs
applicatifs (tous services)** et la recherche **Erreurs applicatives (level=ERROR /
HTTP 5xx)**. Import sur cluster vierge :
`setup-kibana-dashboards.ps1 -ImportOnly`.

**H5. Comment filtre-t-on les logs d'un service, puis ses erreurs ?**
```
kubernetes.labels.app_kubernetes_io/component : "jobs-api"
level : ("ERROR" or "CRITICAL")
kubernetes.namespace_name : "dotnetgigs" and level : "ERROR"
```

**H6. Pourquoi tous les logs apparaissaient-ils en `INFO` au début ?**
ASP.NET Core colore le niveau avec des **séquences d'échappement ANSI** : la ligne réelle
est `\x1b[41m\x1b[30mfail\x1b[39m...`. Le parseur Fluent Bit doit absorber ces codes
pour extraire le niveau, ce qu'il fait désormais. À noter :
`Logging__Console__DisableColors` est **inopérant** en ASP.NET Core 2.1 (la liaison des
options de fournisseur depuis la configuration n'existe qu'à partir de .NET Core 3.0).

**H7. Deux autres causes de « rien dans Kibana » ?**
1. Fluent Bit lit en **fin de fichier** : les lignes écrites avant son installation ne
   sont pas reprises — il faut générer du trafic.
2. Les applications sont muettes : les `appsettings.json` livrés fixent le niveau à
   `Warning`. Le chart le passe à `Information` via `logLevel` dans les values.

**H8. Pourquoi Elasticsearch 7.17.28 et pas 8.x, ni la 7.17.3 par défaut ?**
Le chart 8.x impose `ELASTIC_PASSWORD` dans sa sonde et injecte
`cluster.initial_master_nodes`, incompatible avec `discovery.type: single-node`. Et
l'image 7.17.3 par défaut du chart est inutilisable : son JDK ne lit pas les **cgroups
v2** (utilisés par WSL2) et la JVM plante au démarrage
(`CgroupInfo.getMountPoint()`). La 7.17.28 fonctionne nativement en HTTP sans
authentification.

---

## I — Sécurité

**I1. Comment garantit-on l'accès HTTPS uniquement depuis l'extérieur ?**
Un certificat **auto-signé avec SAN** généré par
[generate-tls-cert.ps1](../scripts/generate-tls-cert.ps1), stocké dans un Secret
`kubernetes.io/tls` et référencé par la section `tls` de l'Ingress. Les annotations
`ssl-redirect` / `force-ssl-redirect` font répondre **308** à toute requête HTTP. Le SAN
est obligatoire : navigateurs et `curl` rejettent un certificat qui n'en a pas depuis
2017.

**I2. Pourquoi la clé privée n'est-elle pas dans le dépôt ?**
Parce qu'un dépôt Git n'est pas un coffre. Le chart sait créer le Secret TLS depuis les
values (`ingress.tls.create`), mais ce mode est **désactivé par défaut** : la méthode
recommandée génère le certificat et crée le Secret directement dans le cluster.

**I3. Qu'y a-t-il dans les Secrets Kubernetes, et quelle subtilité a-t-on rencontrée ?**
Le mot de passe `sa` de SQL Server et les **chaînes de connexion complètes**. Kubernetes
ne sait pas interpoler un Secret au milieu d'une variable d'environnement : une variable
vient soit entièrement d'un littéral, soit entièrement d'une clé de Secret. Les chaînes
sont donc assemblées dans le template et stockées dans le Secret — le mot de passe
n'apparaît jamais dans un manifeste de Deployment.

**I4. Les Secrets Kubernetes sont-ils chiffrés ?**
Non par défaut : ils sont encodés en base64 dans etcd. Ils évitent l'exposition dans les
manifestes et permettent le RBAC dessus, mais une vraie protection demande le chiffrement
au repos (`EncryptionConfiguration`) ou un coffre externe (Azure Key Vault + CSI
driver). C'est la limite assumée du projet.

**I5. Comment le RBAC est-il appliqué ?**
`identity-api` dispose d'un **ServiceAccount dédié** dont le Role autorise uniquement
`get`/`list`/`watch` sur **une seule ConfigMap nommée**
([templates/rbac-identity.yaml](../charts/dotnetgigs/templates/rbac-identity.yaml)). Les
autres microservices se voient retirer le montage du jeton
(`automountServiceAccountToken: false`), n'ayant aucun besoin de l'API Kubernetes.
Preuve :
```powershell
kubectl auth can-i --as=system:serviceaccount:dotnetgigs:identity-api get configmaps -n dotnetgigs  # yes
kubectl auth can-i --as=system:serviceaccount:dotnetgigs:identity-api get secrets    -n dotnetgigs  # no
```

**I6. Role ou ClusterRole ? Quelle différence ?**
Un **Role** est limité à un namespace, un **ClusterRole** porte sur tout le cluster.
Nous utilisons un Role + RoleBinding dans `dotnetgigs` : le moindre privilège.

**I7. Quels durcissements au niveau des conteneurs ?**
`capabilities: drop: ALL`, `allowPrivilegeEscalation: false`, exécution en non-root.

**I8. Pourquoi Redis et RabbitMQ ont-ils eu besoin d'un `fsGroup` ?**
Conséquence directe du `drop: ALL` : sans `CAP_CHOWN`, leurs entrypoints échouent à
chowner leur répertoire de données (`Operation not permitted`) et les pods bouclent en
`CrashLoopBackOff`. En démarrant directement sous l'UID applicatif, l'entrypoint saute
le chown, et `fsGroup` fait ajuster la propriété du volume par le kubelet avant le
démarrage du conteneur.

**I9. Récapituler les couches de sécurité du projet.**
Exposition minimale (un seul service public, HTTPS obligatoire) · cloisonnement réseau
(refus par défaut + ouverture flux par flux) · identité et droits (ServiceAccount dédié,
RBAC de moindre privilège, jeton refusé aux autres) · secrets hors manifestes ·
durcissement des conteneurs.

---

## J — Helm et automatisation

**J1. Que contient le chart, et que ne contient-il volontairement pas ?**
Il contient Deployments, StatefulSets, Services, PVC, Secret, Ingress, HPA,
NetworkPolicy, PDB, ServiceAccount/Role/RoleBinding — **31 ressources**. Il ne contient
**pas** de contrôleur d'ingress, comme l'exige l'énoncé, ni la pile de supervision et de
logs (installées par charts tiers via `deploy-observability.ps1`).

**J2. Pourquoi Helm plutôt que des manifestes `kubectl apply` ?**
Paramétrage par environnement avec un seul code source (`values-kind` / `values-aks`),
déploiement atomique et versionné (`helm history`, `helm rollback`), suppression propre
de l'ensemble (`helm uninstall`), et génération en boucle : les quatre microservices
sortent d'un même template.

**J3. Qu'apporte la boucle `range` sur `.Values.microservices` ?**
[microservices.yaml](../charts/dotnetgigs/templates/microservices.yaml) génère
Deployment + Service pour chaque entrée des values. Ajouter un cinquième microservice,
c'est ajouter un bloc de values — aucun nouveau template, et aucune divergence possible
entre services (étiquettes, sondes, sécurité, affinité restent homogènes).

**J4. À quoi sert `_helpers.tpl` ?**
Il centralise les étiquettes normalisées (`app.kubernetes.io/*` + `dotnetgigs.io/tier`),
la résolution du nom d'image (registre + tag + politique de tirage) et la **génération
des blocs d'affinité** à partir des poids des values. Une seule définition, utilisée
partout.

**J5. Comment valide-t-on le chart avant déploiement ?**
```powershell
helm lint charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml
helm template dotnetgigs charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml |
  kubectl apply -f - --dry-run=server -n dotnetgigs
```
`helm lint` vérifie la structure, `--dry-run=server` fait valider les manifestes par
l'API server réel (schémas, versions d'API, admission).

**J6. À quoi servent les étiquettes, concrètement ?**
Elles ne sont pas cosmétiques : les Services sélectionnent leurs pods par étiquette, les
NetworkPolicy désignent les flux par `app.kubernetes.io/component`, les règles
d'affinité par les mêmes sélecteurs, les requêtes Kibana filtrent par
`kubernetes.labels.app_kubernetes_io/component` et `dotnetgigs.io/tier`, et les
commandes d'exploitation s'en servent
(`kubectl get pods -L app.kubernetes.io/component`).

---

## K — Questions transverses

**K1. Qu'apporte Kubernetes par rapport au `docker-compose` fourni, en trois points
concrets issus de ce projet ?**
1. **Auto-réparation** : le crash de démarrage d'`identity-api` est résolu sans
   intervention, là où compose le laissait mort.
2. **Scalabilité** : réplicas et HPA — compose n'a pas d'équivalent piloté par métrique.
3. **Cloisonnement et exposition** : un seul service public en HTTPS, flux internes
   autorisés un par un, alors qu'un réseau compose est plat.
À quoi s'ajoutent la planification par ressources, les sondes et le déploiement
reproductible par chart.

**K2. Où se trouve chaque livrable exigé par l'énoncé ?**

| Exigence | Emplacement |
|---|---|
| Dockerfile de chaque service | `appscore/*/Dockerfile` |
| Manifestes / templates | `charts/dotnetgigs/templates/` |
| Chart Helm complet | `charts/dotnetgigs/` |
| Config Prometheus | `infra/monitoring/prometheus-values.yaml` |
| Config Grafana + tableau de bord | `infra/monitoring/grafana-values.yaml`, `grafana-dashboard-dotnetgigs.json` |
| Config pile de logs | `infra/logging/` (+ objets Kibana en NDJSON) |
| README (build, déploiement, accès, vérification) | [README.md](../README.md) |
| Schéma d'architecture | `docs/architecture.svg` / `.png` |
| AUTHORS.TXT | [AUTHORS.TXT](../AUTHORS.TXT) — **à compléter** |

**K3. Quelles sont les limites connues du projet ?**
Certificat auto-signé (pas d'autorité reconnue, pas de cert-manager / Let's Encrypt) ·
Secrets en base64 dans etcd, pas de coffre externe · pas de restriction d'egress ·
SQL Server en mono-instance (pas de haute disponibilité de la base) · RabbitMQ en nœud
unique · Elasticsearch en `single-node` sans authentification · pas de chaîne CI/CD
(le déploiement est scripté, pas déclenché automatiquement) · sondes de vivacité
volontairement simples.

**K4. Que feriez-vous d'abord pour passer en production ?**
cert-manager + certificat reconnu, un coffre à secrets (Azure Key Vault via le CSI
driver), base de données managée (Azure SQL) plutôt qu'un pod, Elasticsearch en cluster
avec authentification et rétention, une CI/CD (build + push + `helm upgrade` sur tag),
et des alertes Prometheus (Alertmanager) en plus de la simple collecte.

**K5. Quelles sont les cinq commandes à connaître par cœur pour la démonstration ?**
```powershell
kubectl -n dotnetgigs get pods -o wide -L app.kubernetes.io/component,dotnetgigs.io/tier
kubectl -n dotnetgigs get all,ingress,networkpolicy,pdb,secret,sa
kubectl -n dotnetgigs top pods
kubectl -n dotnetgigs get hpa -w
kubectl -n dotnetgigs describe pod <POD>
```

Et les trois redirections de port à ouvrir avant de passer :

```powershell
kubectl -n monitoring port-forward svc/prometheus-server 9090:80   # Prometheus
kubectl -n monitoring port-forward svc/grafana 3000:80             # Grafana (admin / dotnetgigs)
kubectl -n logging    port-forward svc/kibana-kibana 5601:5601      # Kibana
```
