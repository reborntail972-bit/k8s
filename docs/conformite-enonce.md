# Conformité à l'énoncé — audit du dépôt

Comparaison ligne par ligne de [projet.md](../projet.md) avec l'état réel du dépôt.
Chaque ligne renvoie au fichier qui fait foi, de façon qu'un relecteur puisse vérifier
sans exécuter le cluster.

Légende : **OK** exigence couverte · **ÉCART** à corriger · **À PROUVER** fait mais sans
trace dans le dépôt · **CHOIX** divergence volontaire et documentée.

---

## Verdict

**Toutes les exigences techniques de l'énoncé sont couvertes.** Le seul écart restant est
administratif, pas technique — mais l'énoncé le nomme explicitement, donc il suffirait à
faire perdre des points.

| | Nombre |
|---|---|
| Exigences techniques couvertes | 24 / 24 |
| Écarts de rendu à corriger | 1 (3 résolus depuis) |
| Points à prouver (faits, mais sans trace dans le dépôt) | 2 |
| Divergences volontaires et documentées | 5 |

L'écart restant :

1. **`AUTHORS.TXT` est incomplet** : nom de groupe, section, et un bloc
   « À COMPLÉTER » à la place des responsabilités effectives, que l'énoncé exige
   nommément. Le fichier contient une proposition de répartition à relire et valider
   par les quatre membres.

Résolus depuis la première rédaction de cet audit :

2. ~~Le dépôt n'est pas un dépôt Git.~~ **Résolu** : dépôt Git initialisé, branche `main`,
   poussé sur le compte du groupe.
3. ~~Le PowerPoint décrit une autre implémentation.~~ **Résolu** : le deck a été
   entièrement réécrit (`projetk8s.pptx`) et vérifié affirmation par affirmation contre
   le dépôt — voir [revue-presentation-pptx.md](revue-presentation-pptx.md).
4. ~~Le schéma d'architecture ne montre pas Grafana.~~ **Résolu** : zone `monitoring`
   portée à quatre composants, PNG régénéré.

---

## 1. Applications et analyse du besoin

| Exigence de l'énoncé | État | Preuve |
|---|---|---|
| Déployer web, applicants.api, identity.api, jobs.api, sql.data, rabbitmq | **OK** | 7 composants déployés (les 6 de l'énoncé + `user-data`/Redis, imposé par la section Performance) |
| Analyser le `docker-compose` pour en déduire liens et variables d'environnement | **OK** | [README §1](../README.md#relations-réelles-entre-services) : tableau des liaisons, établi par le compose **puis vérifié dans le code C#** |
| « web consomme applicants.api et jobs.api » | **CHOIX** | `web` n'appelle `applicants-api` par aucun flux HTTP : son code ne connaît que `JobsApiUrl` et `IdentityApiUrl`. Le lien existe en **AMQP** (`jobs-api` publie, `applicants-api` consomme). Documenté dans le README et dans [networkpolicies.yaml](../charts/dotnetgigs/templates/networkpolicies.yaml) |
| Poser des questions au développeur / adapter par configuration | **OK** | 3 modifications, toutes de configuration, aucune ligne de C# : mot de passe sorti de l'image SQL, seed idempotent avec attente active, healthchecks du compose ([README §8](../README.md#modifications-apportées-au-code-fourni)) |

## 2. Conteneur

| Exigence | État | Preuve |
|---|---|---|
| Créer les fichiers générant une image par app | **OK** | 5 images construites par [build-images.ps1](../scripts/build-images.ps1) ; Dockerfile multi-stage (`sdk` pour compiler, `aspnet` pour exécuter) |
| Préparer les images (image de base, ports, réseau) | **OK** | `aspnet:2.1-stretch-slim` (runtime seul), `EXPOSE 80`, `mssql/server:2017-latest` pour la base |
| Envoyer les images vers un **dépôt privé** (Docker Hub ou Azure) | **À PROUVER** | Les scripts existent ([push-images.ps1](../scripts/push-images.ps1), [create-pull-secret.ps1](../scripts/create-pull-secret.ps1)) et la procédure est documentée, **mais le dépôt ne contient aucune trace que le push a été fait et le dépôt basculé en privé**. Sur Docker Hub, un `push` crée le dépôt **public** : la bascule est manuelle. À faire et à capturer |

> **Action** : exécuter `build-images.ps1 -Registry docker.io/<compte>` puis
> `push-images.ps1`, basculer le dépôt en privé, et conserver une capture + la sortie de
> `kubectl -n dotnetgigs get secret` montrant le secret de tirage.

## 3. Hébergement

| Exigence | État | Preuve |
|---|---|---|
| Déploiement dans Kubernetes, tous paramètres au choix du groupe | **OK** | Cluster kind 3 nœuds ([kind-cluster.yaml](../infra/kind/kind-cluster.yaml)) ; réplicas, PVC, Services, Ingress paramétrés dans les values |
| Mise en réseau **dans** le cluster | **OK** | 7 Services en `ClusterIP`, résolution par DNS du cluster |
| Seules les apps à appeler de l'extérieur sont ouvertes | **OK** | Une seule règle d'Ingress, vers `web`. Aucun NodePort, aucun LoadBalancer : `kubectl -n dotnetgigs get svc` |
| Volume physique | **OK** | 3 PVC par `volumeClaimTemplates` : SQL 8 Gi, Redis 2 Gi, RabbitMQ 2 Gi |
| Utiliser les **étiquettes** pour organiser | **OK** | `app.kubernetes.io/*` + `dotnetgigs.io/tier` posés par [_helpers.tpl](../charts/dotnetgigs/templates/_helpers.tpl). Elles sont **fonctionnelles** : sélecteurs de Services, NetworkPolicy, affinité, filtres Kibana |
| Cluster de production sur AKS **ou en local** | **OK** | Option locale retenue (kind), et la procédure AKS complète est fournie avec `values-aks.yaml` ([README §5.2](../README.md#52-cluster-azure-aks)) |

## 4. Performance

### Ressources

| Exigence | Demandé | Déclaré | État |
|---|---|---|---|
| web | CPU 4m / MEM 900Mi | 4m / 900Mi | **OK** |
| applicants.api | CPU 0.5 / 500Mi | 500m / 500Mi | **OK** |
| identity.api | CPU 0.5 / 500Mi | 500m / 500Mi | **OK** |
| jobs.api | CPU 0.5 / 500Mi | 500m / 500Mi | **OK** |
| user.data | CPU 4m / 500Mi | 4m / 500Mi | **OK** |
| Limite web | CPU 1 / 2000Mi | 1 / 2000Mi | **OK** |
| Limites des 3 API | CPU 1 / 1500Mi | 1 / 1500Mi | **OK** |
| « chaque pod devra avoir une limite CPU, mémoire **et disque** » | — | `ephemeral-storage` déclaré en requests et limits (14 occurrences dans les values) | **OK** |
| Limites de `sql-data`, `user-data`, `rabbitmq` | non précisées par l'énoncé | 1500m/3Gi, 500m/1Gi, 500m/1Gi | **CHOIX** (l'énoncé exige une limite pour *chaque* pod ; ces valeurs sont les nôtres) |

### Redémarrage, affinité, scalabilité

| Exigence | État | Preuve |
|---|---|---|
| Les pods redémarrent automatiquement s'ils tombent | **OK** | `restartPolicy: Always` (défaut sous Deployment/StatefulSet) + recréation par le contrôleur. Démonstration : `kubectl -n dotnetgigs delete pod -l app.kubernetes.io/component=web` |
| Affinité **Web → jobs.api et applicants.api** | **OK** | `colocateWith: [jobs-api, applicants-api]` ([values.yaml:103](../charts/dotnetgigs/values.yaml#L103)) — respectée **même pour `applicants-api`**, avec lequel il n'y a pas de flux HTTP, parce que l'énoncé la demande |
| Affinité **jobs.api et applicants.api → sql.data** | **OK** | `colocateWith: [sql-data]` sur les deux API |
| Affinité **identity.api → user.data** | **OK** | `colocateWith: [user-data]` ([values.yaml:330](../charts/dotnetgigs/values.yaml#L330)) |
| HPA sur au moins un service, basé sur le CPU | **OK** | `autoscaling/v2` sur `jobs-api`, cible 70 % d'utilisation CPU, min 2 / max 5 ([hpa.yaml](../charts/dotnetgigs/templates/hpa.yaml)) |
| Démontrer que les réplicas augmentent sous charge | **OK** | [load-test.ps1](../scripts/load-test.ps1) + mesures : 2 → 3 à t+40 s (89 %), 3 → 4 à t+280 s (79 %) ([README §7](../README.md#autoscaling-hpa)) |
| HPA « par ex. web ou applicants.api » | **CHOIX** | Placé sur `jobs-api` : avec la demande de 4m imposée pour `web`, qui consomme ~3m au repos (75 %), un HPA sur `web` resterait collé à `maxReplicas`. Activable par `--set microservices.web.hpa.enabled=true` |

## 5. Bilan de santé

| Exigence | État | Preuve |
|---|---|---|
| Sondes de **préparation** | **OK** | Sur les 7 composants ; celles de `jobs-api` et `applicants-api` **interrogent réellement la base** |
| Sondes de **vivacité** | **OK** | Sur les 7 composants (TCP pour les applications : choix expliqué dans le README) |
| Sondes de démarrage | **CHOIX** (non demandé) | Ajoutées en plus, pour laisser SQL Server créer ses bases sans que la vivacité tue les pods |
| « mesures par métrique » | **OK** | Prometheus, 18 cibles `up` ([prometheus-values.yaml](../infra/monitoring/prometheus-values.yaml)) |
| Métriques de l'**état du cluster** | **OK** | kube-state-metrics |
| Métriques de ressources des **nœuds** | **OK** | node-exporter (DaemonSet, ×3) |
| Métriques de ressources des **pods** | **OK** | cAdvisor, collecté par le job `kubernetes-nodes-cadvisor` |
| Métriques de travail du **plan de contrôle** | **OK** | apiserver, kube-scheduler, kube-controller-manager, etcd — rendus accessibles par `kubeadmConfigPatches`, car ils n'écoutent que sur `127.0.0.1` par défaut |
| **Metrics server et kube-state-metrics** (tous deux nommés par l'énoncé) | **OK** | metrics-server installé par [bootstrap-cluster.ps1](../scripts/bootstrap-cluster.ps1) (avec `--kubelet-insecure-tls` sur kind) ; kube-state-metrics par le chart Prometheus. Les deux ne font pas la même chose |
| Données affichées **dans un Prometheus** | **OK** | Interface Prometheus + requêtes PromQL de contrôle fournies |
| Grafana | **CHOIX** (non demandé) | Ajouté en complément, tableau de bord versionné en JSON, Prometheus restant la source de vérité ([grafana-values.yaml](../infra/monitoring/grafana-values.yaml)) |

## 6. Sécurité

| Exigence | État | Preuve |
|---|---|---|
| Apps accessibles **uniquement en HTTPS** depuis l'extérieur | **OK** | Annotations `ssl-redirect` / `force-ssl-redirect` : toute requête HTTP reçoit un **308**. Vérifiable au `curl` |
| Certificat SSL **auto-signé** associé au cluster | **OK** | [generate-tls-cert.ps1](../scripts/generate-tls-cert.ps1) : OpenSSL en conteneur, SAN obligatoire, Secret `dotnetgigs-tls` de type `kubernetes.io/tls`. La clé privée est supprimée et n'entre jamais dans Git |
| **ServiceAccount dédié** pour au moins un microservice, droits restreints (RBAC) | **OK** | `identity-api` : Role limité à `get`/`list`/`watch` sur **une seule ConfigMap nommée** ([rbac-identity.yaml](../charts/dotnetgigs/templates/rbac-identity.yaml)). Les autres services n'ont **pas de jeton** (`automountServiceAccountToken: false`). Preuve : `kubectl auth can-i --as=system:serviceaccount:dotnetgigs:identity-api get secrets -n dotnetgigs` → `no` |
| **Au moins une** NetworkPolicy | **OK** | **7** : refus par défaut en entrée, puis ouverture flux par flux. Les deux exemples cités par l'énoncé (« seule web peut appeler identity.api », « seules les API peuvent parler à sql.data ») sont implémentés tels quels |
| — | **CHOIX** (non demandé) | Conteneurs non-root, `capabilities: drop: ALL`, `allowPrivilegeEscalation: false`, Secrets pour le mot de passe et les chaînes de connexion |

> Point à savoir défendre : les NetworkPolicy ne sont appliquées que si le CNI les
> implémente. Le cluster utilise **Calico** (kindnet les accepte sans les appliquer), et
> le cloisonnement est vérifié par test de connexion, pas seulement déclaré.

## 7. Logs

| Exigence | État | Preuve |
|---|---|---|
| Pile complète **EFK ou ELK** | **OK** | EFK : Elasticsearch 7.17.28, Fluent Bit (DaemonSet), Kibana ([infra/logging/](../infra/logging/)) |
| Dashboard montrant les logs **d'un service donné sur une période** | **OK** | Tableau de bord « DotNetGigs - Logs applicatifs » + recherche « Logs applicatifs (tous services) », filtrable par `app_kubernetes_io/component`, avec le sélecteur de période de Kibana |
| Filtre/recherche retrouvant les **erreurs d'un service** (level=ERROR, 5xx) | **OK** | Recherche sauvegardée « Erreurs applicatives (level=ERROR / HTTP 5xx) » ; champ `level` normalisé par le pipeline Fluent Bit |
| Objets Kibana livrés avec le projet | **OK** | [kibana-saved-objects.ndjson](../infra/logging/kibana-saved-objects.ndjson), réimportable sur cluster vierge |

## 8. Déploiement automatisé

| Exigence | État | Preuve |
|---|---|---|
| Système de déploiement automatisé via **HELM** | **OK** | Chart [charts/dotnetgigs/](../charts/dotnetgigs/), déployé en une commande |
| Le paquet contient pods, déploiements, services, ingress | **OK** | 30 ressources (34 sur AKS) : Deployments, StatefulSets, Services, Ingress, PVC, Secret, HPA, NetworkPolicy, PDB, RBAC |
| **Pas de contrôleur d'ingress** dans le paquet | **OK** | Vérifié : le chart ne contient aucun DaemonSet ni IngressClass ; seul `ingressClassName: nginx` désigne le contrôleur, installé séparément par `bootstrap-cluster.ps1` |
| Automatiser le déploiement **sur d'autres clusters** | **OK** | `values-kind.yaml` / `values-aks.yaml` : mêmes templates, seuls l'hôte, le registre et le dimensionnement changent |

## 9. Groupe et fonctionnement

| Exigence | État | Remarque |
|---|---|---|
| Groupe de 3 ou 4 personnes | **OK** | 4 membres |
| Nom de groupe enregistré | **ÉCART** | `AUTHORS.TXT` porte encore « (nom de groupe a renseigner) » |
| Répartition équitable, **≥ 50 % de technique par membre** | **ÉCART** | Une proposition de répartition en 4 lots techniques existe, mais le fichier indique « À COMPLÉTER PAR LE GROUPE » : elle doit être relue et validée |
| Système de contrôle de sources (encouragé) | **OK** | Dépôt Git sur la branche `main`, poussé sur le compte du groupe |

## 10. Soutenance et rendu

| Exigence | État | Remarque |
|---|---|---|
| Rendu via un dépôt **GIT ou SVN**, un seul compte par groupe | **OK** | Dépôt Git poussé sur un seul compte ; reste à communiquer l'URL dans le mail de rendu |
| `AUTHORS.TXT` : membres (un par ligne) + responsabilités effectives | **ÉCART** | Membres OK, responsabilités à valider, nom de groupe et section à renseigner |
| Mail à vincent.leclerc@ynov.com, objet contenant **section + nom du projet** | **À FAIRE** | Avant le 11 janvier 2027, 23h59 |
| Dockerfile de chaque service | **OK** | `appscore/*/Dockerfile` (4 applications + base de données) |
| Manifestes Kubernetes ou templates Helm | **OK** | `charts/dotnetgigs/templates/` |
| Chart Helm complet | **OK** | `charts/dotnetgigs/` avec `Chart.yaml`, values de référence commentées et 3 jeux de values |
| Fichiers de configuration **Prometheus + pile de logs** | **OK** | `infra/monitoring/`, `infra/logging/` |
| README : comment **builder les images** | **OK** | [§4](../README.md#4-construire-les-images) |
| README : comment **déployer sur un cluster vierge** | **OK** | [§3](../README.md#3-démarrage-rapide) et [§5](../README.md#5-déployer-sur-un-cluster-vierge) |
| README : comment **accéder aux applications** (URL, ports, ingress) | **OK** | [§6](../README.md#6-accéder-aux-applications) |
| README : comment **vérifier l'état du cluster** (kubectl, dashboards) | **OK** | [§7](../README.md#7-vérifier-létat-du-cluster) |
| Schéma d'architecture : microservices et dépendances | **OK** | [architecture.svg](architecture.svg) |
| Schéma : Services, ingress, base, bus MQ | **OK** | Tous présents, avec ports et types d'objets |
| Schéma : flux réseau internes / externes | **OK** | Légende à 4 types de flux : externe HTTPS, interne synchrone, asynchrone AMQP, métriques et logs |
| Schéma à jour | **OK** | Grafana ajouté dans la zone `monitoring`, PNG régénéré |
| Présentation de 20 min, 4 intervenants | **OK** | `projetk8s.pptx`, 15 diapositives, vérifié affirmation par affirmation contre le dépôt : voir [revue-presentation-pptx.md](revue-presentation-pptx.md). Reste à écrire les notes d'orateur et à répartir les prises de parole |

---

## Divergences volontaires, à savoir défendre

Ce sont les cinq points où le dépôt s'écarte de la lettre de l'énoncé. Chacun est un
choix justifié, documenté dans le README, et probablement l'objet d'une question du jury.

1. **`web` n'appelle pas `applicants-api` en HTTP** — le code ne le fait pas ; le lien
   passe par RabbitMQ. La NetworkPolicy refuse donc ce flux. *L'affinité demandée entre
   les deux est malgré tout respectée.*
2. **Le HPA est sur `jobs-api`, pas sur `web`** — la demande de 4m imposée rendrait un
   HPA sur `web` ininterprétable (75 % d'utilisation au repos).
3. **Les noms contiennent des tirets** (`jobs-api` et non `jobs.api`) — un nom de Service
   Kubernetes suit la RFC 1035 et ne peut pas contenir de point.
4. **Grafana a été ajouté** alors que l'énoncé demande Prometheus — en complément, pas en
   remplacement ; désactivable par `-SkipGrafana`.
5. **Des limites ont été fixées pour `sql-data`, `user-data` et `rabbitmq`**, que
   l'énoncé ne chiffre pas, puisqu'il exige une limite pour *chaque* pod.

## Au-delà de l'énoncé

À mentionner en soutenance, mais après avoir couvert les exigences : StatefulSets avec
PVC dédiés plutôt que des Deployments pour les composants avec état · anti-affinité des
réplicas et PodDisruptionBudget · sondes de démarrage · 7 NetworkPolicy au lieu de la
seule demandée · durcissement des conteneurs (non-root, `drop: ALL`) · cluster
multi-nœuds étiqueté avec Calico · Grafana et son tableau de bord versionné · values AKS
prêtes à l'emploi · 9 scripts PowerShell idempotents · objets Kibana versionnés en
NDJSON · documentation de révision ([questionnaire-comprehension.md](questionnaire-comprehension.md),
[questionnaire-soutenance.md](questionnaire-soutenance.md)).

---

## À faire avant le rendu

1. ~~`git init`, premier commit, dépôt distant sur un seul compte du groupe, push.~~ **Fait.**
2. Compléter `AUTHORS.TXT` : nom de groupe, section, responsabilités validées par les 4.
3. Pousser les images vers le dépôt privé, le basculer en privé, **garder une preuve**.
4. ~~Ajouter Grafana au schéma d'architecture, puis régénérer le PNG.~~ **Fait.**
5. ~~Corriger le PowerPoint.~~ **Fait** : deck réécrit et vérifié
   ([revue-presentation-pptx.md](revue-presentation-pptx.md)). Restent les **notes
   d'orateur**, absentes du paquet, et la répartition des prises de parole.
6. Envoyer le mail de rendu à vincent.leclerc@ynov.com, objet = section + nom du projet,
   avant le **11 janvier 2027 à 23h59**.
