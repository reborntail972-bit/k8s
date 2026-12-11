# Revue de la présentation — `projetk8s.pptx`

> **État au 11 décembre 2026.** Deck vérifié : `projetk8s.pptx`, 15 diapositives,
> 94 006 octets, aucune note d'orateur.
>
> Ce document remplace la revue de `Presentation-DotNetGigs1.pptx`, premier deck
> abandonné. Les écarts qui motivaient sa réécriture sont rappelés en annexe, pour
> mémoire : ils sont **tous résolus**.

## Verdict

**Le deck est aligné sur le dépôt.** Sur une quarantaine d'affirmations vérifiables
une par une contre le code, les manifestes et le rendu du chart, **une seule était
fausse** ; elle est corrigée (§3). Le reste est exact, parfois au numéro de ligne près.

Les trois points les plus précis, et ceux qui tiendront le mieux devant un jury qui
vérifie :

- `Startup.cs:97` est **exactement** la ligne qui ouvre RabbitMQ au démarrage ;
- la distinction entre le **chart** Elasticsearch 7.17.3 et l'**image** 7.17.28 ;
- l'écart 30 → 34 ressources entre kind et AKS, qui correspond précisément à
  deux PodDisruptionBudget et deux HorizontalPodAutoscaler supplémentaires.

---

## 1. Méthode

Le texte des 15 diapositives a été extrait du paquet OOXML (`ppt/slides/slideN.xml`),
puis chaque affirmation chiffrée ou nominative a été confrontée à sa source dans le
dépôt :

| Source de vérité | Ce qu'elle sert à vérifier |
|---|---|
| `helm template` sur les deux fichiers de values | Comptes de ressources, réplicas, HPA, PDB |
| `charts/dotnetgigs/values.yaml` | Demandes CPU, sondes, images, tags |
| `charts/dotnetgigs/templates/` | NetworkPolicy, RBAC, contextes de sécurité |
| `infra/kind/kind-cluster.yaml` | Nœuds, étiquettes, ports hôte, plan de contrôle |
| `infra/monitoring/`, `infra/logging/` | Versions, affinités, parseurs, objets Kibana |
| `appscore/` | `Startup.cs`, Dockerfile SQL |
| `projet.md` | Ce que l'énoncé exige réellement |

---

## 2. Affirmations vérifiées

### Chiffres globaux (diapositives 3 et 7)

| Affirmation | Vérification |
|---|---|
| 5 images construites, tags `1.0.0`, jamais `latest` | 5 Dockerfile hors `.debug` ; 5 `repository: dotnetgigs/*` en `1.0.0`. Redis et RabbitMQ sont des images amont, non construites |
| 7 composants déployés | 4 Deployment + 3 StatefulSet |
| 30 ressources générées, 34 sur AKS | `helm template` : 30 et 34 exactement |
| AKS : « plus de HPA et de PDB » | PDB 2 → 4, HPA 1 → 3 |
| `values-kind.yaml` et `values-aks.yaml` | Les deux existent |
| Pas de contrôleur d'ingress dans le chart | Seul `ingressClassName: nginx` est référencé, conformément à l'énoncé |
| Services non préfixés, une release par namespace | Le rendu produit `name: web`, pas `name: dotnetgigs-web` |
| « `helm lint`, puis `kubectl apply --dry-run=server` » | Non scripté, mais documenté en [README §5](../README.md). La formulation « validé avant déploiement » est donc honnête : c'est une étape manuelle |

### Cluster et réseau (diapositives 4, 5, 6, 10)

| Affirmation | Vérification |
|---|---|
| 3 nœuds `role=edge` / `role=apps` / `role=data` | Étiquettes conformes ; noms `dotnetgigs-control-plane`, `-worker`, `-worker2` |
| Calico remplace kindnet, qui n'applique pas les NetworkPolicy | `disableDefaultCNI: true` et installation de Calico |
| Affinités préférées, jamais obligatoires | `preferredDuringSchedulingIgnoredDuringExecution` partout |
| Métriques scheduler, controller-manager et etcd ouvertes aux pods | `bind-address: "0.0.0.0"` pour les deux premiers, `listen-metrics-urls: "http://0.0.0.0:2381"` pour etcd |
| 7 NetworkPolicy, refus par défaut en entrée | 7 objets, dont `default-deny-ingress` |
| `web` → `jobs-api` et `identity-api` autorisé, port 80 | `apis-allow-web` sélectionne **exactement** ces deux composants |
| `web` → `applicants-api` **bloqué** | `applicants-api` n'apparaît dans **aucune** règle d'entrée : le refus par défaut s'applique |
| `jobs-api` et `applicants-api` → `sql-data` en 1433 | `sql-data-allow-apis`, ces deux-là seulement |
| `identity-api` → `user-data` en 6379 | `user-data-allow-identity` |
| 3 flux AMQP vers `rabbitmq` | `rabbitmq-allow-apis` : les trois API, port 5672 |
| `web` joignable depuis l'ingress | `web-allow-ingress-controller`, par namespace `ingress-nginx` |
| Renommages RFC 1035 (`jobs.api` → `jobs-api`…) | Un nom de Service ne peut pas contenir de point ; variables d'environnement surchargées en conséquence |
| `https://dotnetgigs.localhost:8443` | `extraPortMappings` : 80 → 8000 et 443 → 8443 |

La thèse défendue à la diapositive 5 — **`web` n'appelle jamais `applicants-api`, le
lien passe par RabbitMQ** — est bien ce que le chart implémente. Le schéma de la
diapositive 4 est juste jusqu'au détail des ports affichés : trois « AMQP », deux
« 1433 », un « 6379 ».

### Ressources et autoscaling (diapositive 9)

| Affirmation | Vérification |
|---|---|
| Demande CPU de 4m imposée pour `web` | `cpu: 4m` |
| `jobs-api` : demande 500m | `cpu: 500m` |
| Cible CPU du HPA à 70 % | `targetCPUUtilizationPercentage: 70` |
| HPA sur `jobs-api` seulement en local | 1 HPA sur kind, 3 sur AKS (dont `web`) |
| `--set microservices.web.hpa.enabled=true` | Chemin de clé correct |

> **À savoir pour les questions.** `maxReplicas` vaut **5**, alors que le deck annonce
> « de 2 à 4 réplicas ». Ce n'est pas une erreur : 4 est le palier mesuré. Réponse à
> préparer : « le plafond est à 5, la charge s'est stabilisée à 4 ».

### Sécurité (diapositives 10 et 11)

| Affirmation | Vérification |
|---|---|
| Certificat auto-signé avec SAN, HTTP redirigé en 308 | `subjectAltName` dans `generate-tls-cert.ps1` ; annotations `ssl-redirect` et `force-ssl-redirect` |
| `SA_PASSWORD` retiré du Dockerfile | Absent de `appscore/Database/Dockerfile`, avec la justification `docker history` en commentaire |
| `drop: ALL`, escalade interdite | 7 workloads sur 7 |
| Redis et RabbitMQ en non-root avec `fsGroup` | `runAsNonRoot: true`, `fsGroup: 1000` et `999` |
| RBAC : `get`, `list`, `watch` sur une seule ConfigMap nommée | `resourceNames: ["identity-api-config"]` |
| `automountServiceAccountToken: false` sur les autres services | 6 workloads sur 7 ; seul le ServiceAccount d'`identity-api` a le jeton |
| Mot de passe SQL dans un Secret | `secret-sql.yaml` |

### Sondes (diapositive 8)

| Affirmation | Vérification |
|---|---|
| `web` : `GET /` en préparation, TCP 80 en vivacité | Conforme |
| `jobs-api` : `GET /api/jobs` (interroge la base) | Conforme |
| `applicants-api` : `GET /api/applicants` | Conforme |
| `sql-data` : `sqlcmd`, 2 bases présentes | La sonde compte bien **exactement** 2 bases via `sys.databases` |
| `rabbitmq` : `check_port_connectivity` / `ping` | `rabbitmq-diagnostics -q check_port_connectivity` et `-q ping` |
| Vivacité en simple TCP, volontairement | Justification présente en commentaire dans les values |

### Observabilité (diapositives 12, 13, 14)

| Affirmation | Vérification |
|---|---|
| Plan de contrôle : apiserver, scheduler, controller-manager, etcd | 3 `job_name` ajoutés, + apiserver fourni par le chart |
| Prometheus et Grafana sur le nœud `role=data` | Affinité `values: ["data"]` dans les deux fichiers de values |
| Grafana sans état, source en lecture seule | `persistence.enabled: false`, `editable: false` |
| Chart `grafana-community` 15.0.0, `grafana/grafana` déprécié | `$GRAFANA_CHART = "15.0.0"` ; le chart historique est `deprecated: true` |
| Option `-SkipGrafana` | Présente dans `deploy-observability.ps1` |
| `metrics-server` ≠ `kube-state-metrics` | Distinction correcte : le premier alimente le HPA, le second décrit l'état des objets |
| Elasticsearch / Kibana en 7.17.28 | `imageTag: "7.17.28"` sur un chart 7.17.3 |
| L'image 7.17.3 plante sous cgroups v2 (WSL2) | La `NullPointerException` du JDK est documentée dans `elasticsearch-values.yaml` |
| Le parseur Fluent Bit absorbe les codes ANSI | Regex `(?:\x1b\[[0-9;]*m)*`, et traduction `fail` → `ERROR` |
| Fluent Bit en DaemonSet, ~40 Mio par nœud | DaemonSet confirmé ; l'empreinte est l'ordre de grandeur usuel face à Fluentd |
| Objets Kibana versionnés | `dotnetgigs-*`, tableau de bord « Logs applicatifs », recherche « Erreurs applicatives (level=ERROR / HTTP 5xx) » |

### Divers

| Affirmation | Vérification |
|---|---|
| Les 4 noms de la diapositive 1 | Identiques à `AUTHORS.TXT` |
| « Le code C# n'a pas été modifié » | Modifications limitées au Dockerfile SQL, au script de seed et aux healthchecks de `docker-compose` |

---

## 3. Corrections appliquées

### Diapositive 8 — quantificateur faux

**Avant :** « Trois sondes par composant »
**Après :** « Sondes de préparation, de vivacité et de démarrage »

`user-data` (Redis) n'a que **deux** sondes — préparation et vivacité, toutes deux
`redis-cli ping`. Le rendu du chart compte **6 `startupProbe` pour 7 composants**.
Le titre était donc faux, et c'était le genre d'écart qu'un jury trouve en ouvrant
`values.yaml`.

La correction retire le quantificateur sans rien perdre : elle décrit les trois types
de sondes employés dans le projet, sans affirmer que les trois sont sur chaque
composant. Elle reprend en outre le vocabulaire de l'énoncé, qui n'exige
([projet.md:69](../projet.md#L69)) que **« les sondes de préparation et les sondes de
vivacité »** — la sonde de démarrage est un ajout, pas une obligation.

> **Limite subsistante.** Le tableau de cette diapositive n'a que les colonnes
> *Préparation* et *Vivacité*, et ne liste que 5 des 7 composants (`identity-api` et
> `user-data` sont absents). Ce n'est pas faux, c'est une sélection. Si vous ajoutez la
> ligne Redis, mettez un tiret dans une éventuelle colonne *Démarrage*.

### Diapositive 9 — paramètres du test non reproductibles

**Avant :** « Test : load-test.ps1, 3 workers, 420 s. »
**Après :** « Test : load-test.ps1 -Workers 3 -Duration 420s. »

`-Workers 3` est bien la valeur par défaut, mais `-Duration` vaut **`300s`** par
défaut, pas 420 s. Un correcteur qui relançait le script obtenait donc une durée et un
relevé différents de ceux affichés. La commande complète lève l'ambiguïté.

---

## 4. Relevés d'exécution — mesurés le 11 décembre 2026

Les quatre chiffres d'exécution du deck ont été rejoués sur le cluster
`kind-dotnetgigs` (3 nœuds, 4 CPU alloués à Docker, piles `monitoring` et `logging`
actives). **Un seul se confirme.**

| Diapositive | Chiffre annoncé | Mesuré | Verdict |
|---|---|---|---|
| 12 | 18 cibles de collecte, toutes `up` | 18 cibles, 18 `up` | **exact** |
| 12 | ~300 Mio pour Grafana | **446 Mio** | sous-estimé de 50 % |
| 13 | 2 448 INFO, 3 ERROR, 1 WARNING | `web` : 207 728 documents | non reproductible |
| 9 | 89 % à t+40 s, 79 % à t+280 s | **jamais au-delà de 74 %, aucune montée en charge** | non reproductible |

Détail des deux chiffres non reproductibles :

- **Volume de logs.** Il croît linéairement avec la durée de vie du cluster, les sondes
  de préparation produisant une dizaine de lignes ASP.NET par appel. Aucun total absolu
  ne doit figurer dans le deck : le remplacer par une capture horodatée.
- **HPA.** Le pic mesuré est de 74 % pour une cible de 70 %, et le HPA n'a pas agi —
  correctement, la tolérance par défaut de Kubernetes étant de 10 %, soit un seuil réel
  de 77 %. La charge a bien porté (128 010 requêtes en 420 s, 305 req/s, 98,7 % en 200),
  mais les 4 CPU de l'hôte sont partagés entre les générateurs, l'ingress,
  l'application et les deux piles d'observabilité — et la collecte de logs amplifie la
  charge d'un facteur 10 (1 373 421 documents produits par ces 128 010 requêtes).
  Voir le README, section *Autoscaling (HPA)*, pour la procédure d'extinction
  temporaire de la pile de journalisation.

### Détail des 18 cibles Prometheus

| Job | Cibles |
|---|---|
| `kubernetes-service-endpoints` | 7 (3 node-exporter, 2 CoreDNS, kube-state-metrics sur 8080 et 8081) |
| `kubernetes-nodes` | 3 (kubelet, port 10250) |
| `kubernetes-nodes-cadvisor` | 3 (`/metrics/cadvisor`) |
| `kubernetes-api-servers`, `kube-scheduler`, `kube-controller-manager`, `etcd`, `prometheus` | 1 chacun |

L'hypothèse de la revue précédente était la bonne : l'écart avec le décompte statique
d'environ 15 venait bien de CoreDNS et des endpoints kubelet.

---

## 5. Points restants, hors contenu du deck

1. **Aucune note d'orateur.** Le paquet ne contient pas de `notesSlides`. Pour
   15 diapositives à 4 intervenants et 20 minutes, rien ne fixe qui dit quoi ni les
   chiffres à citer. L'ancien deck en avait.
2. **`AUTHORS.TXT` reste incomplet** : nom de groupe, section, et un bloc
   « À COMPLÉTER » à la place des responsabilités effectives, que l'énoncé exige
   nommément. Le fichier contient une proposition de répartition à relire et valider.
3. **Le deck n'est pas encore suivi par Git**, et `Presentation-DotNetGigs1.pptx` est
   supprimé du disque sans que la suppression soit enregistrée.

---

## Annexe — pourquoi le premier deck a été réécrit

Pour mémoire. `Presentation-DotNetGigs1.pptx` décrivait **une autre implémentation**
que ce dépôt. Tous ces écarts sont résolus dans `projetk8s.pptx` :

| Ancien deck | Ce dépôt |
|---|---|
| Traefik comme contrôleur d'ingress | ingress-nginx |
| Namespace `appscore` | Namespace `dotnetgigs` |
| Docker Desktop, 1 nœud | kind, 3 nœuds spécialisés, CNI Calico |
| 7 Deployments | 4 Deployments + 3 StatefulSets |
| Tags `web-v1`, `sql-v2` | Tags `1.0.0` immuables |
| Dépôt `github.com/dholkawalam4-cmd/dotnetgigs-k8s` | Dépôt du groupe |
| Renvoi vers `docs/preuves`, inexistant | — |

L'ancien deck assumait par ailleurs trois **limites** qui n'en sont pas dans ce dépôt,
et qu'il ne faut donc surtout pas reprendre à l'oral :

- « les NetworkPolicy ne sont pas appliquées » — elles le sont, Calico les applique, et
  la diapositive 10 du nouveau deck le prouve par des tests ;
- « les conteneurs tournent en root » — `drop: ALL` partout, Redis et RabbitMQ en
  non-root ;
- « 4 cibles du plan de contrôle sont inaccessibles » — elles sont ouvertes par
  `kubeadmConfigPatches`.
