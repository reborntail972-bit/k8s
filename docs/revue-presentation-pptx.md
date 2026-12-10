# Revue du PowerPoint `Presentation-DotNetGigs1.pptx` face au dépôt

Document analysé : `Presentation-DotNetGigs1.pptx` (15 diapositives, 4 intervenants,
notes du présentateur présentes), comparé à l'état réel de ce dépôt
(`charts/dotnetgigs/`, `infra/`, `scripts/`, [README.md](../README.md)).

---

## 1. Verdict

**Le PowerPoint n'est pas en accord avec ce dépôt.** Il ne s'agit pas d'erreurs de
détail : le deck présente une **implémentation différente** du même sujet.

| | Ce que présente le PowerPoint | Ce que contient ce dépôt |
|---|---|---|
| Cluster | Docker Desktop, **un seul nœud** | **kind, 3 nœuds** étiquetés `edge`/`apps`/`data` (+ procédure AKS) |
| Réseau (CNI) | réseau Docker Desktop | **Calico** (`disableDefaultCNI: true`) |
| Entrée HTTP | **Traefik** | **ingress-nginx** (`className: nginx`) |
| Namespace | `appscore` | `dotnetgigs` |
| Objets | **7 Deployments**, stratégie `Recreate` | **4 Deployments + 3 StatefulSets** avec `volumeClaimTemplates` |
| Chart | `helm/dotnetgigs` | `charts/dotnetgigs` (+ `values-kind.yaml` / `values-aks.yaml`) |
| NetworkPolicy | **non appliquées** (limite annoncée) | **appliquées et prouvées** par test de connexion |
| Conteneurs | **en root** (limite annoncée) | **non-root**, `drop: ALL`, `fsGroup` |
| Métriques plan de contrôle | **4 cibles inaccessibles** (limite annoncée) | **collectées** via `kubeadmConfigPatches`, 18 cibles `up` |
| Affichage des métriques | **Grafana** + dashboard | Prometheus **et Grafana** (ajouté depuis cette revue : la diapo 10 est désormais conforme sur ce point) |
| Elasticsearch | HTTPS + mot de passe | **7.17.28 en HTTP sans authentification** |
| HPA | sur **web**, 1 → 3 → 2 | sur **jobs-api**, 2 → 3 → 4, `min 2 / max 5` |
| Tags d'images | `web-v1`, `jobs-v1`, `sql-v2` | `dotnetgigs/web:1.0.0`, … `sql-data:1.0.0` |
| Dépôt | `github.com/dholkawalam4-cmd/dotnetgigs-k8s` | ce dossier **n'est pas encore un dépôt Git** |
| Preuves | captures dans `docs/preuves/` | dossier **inexistant** ici |

Autrement dit, **deux travaux parallèles existent dans le groupe** : celui décrit par le
deck (Docker Desktop / Traefik / 7 Deployments) et celui de ce dépôt (kind 3 nœuds /
Calico / nginx / StatefulSets / Helm multi-environnements).

> ### La décision à prendre avant toute correction
> Le dépôt rendu et la présentation **doivent décrire le même cluster**. Un jury qui
> ouvre le README pendant que la diapositive annonce Traefik et un namespace `appscore`
> posera la question, et la réponse sera coûteuse.
>
> Deux chemins possibles :
> - **A — présenter ce dépôt** : il faut corriger 11 des 15 diapositives (détail en
>   section 4). C'est le chemin recommandé si c'est ce dépôt qui est rendu, parce que
>   l'implémentation y est plus complète sur trois exigences notées de l'énoncé
>   (NetworkPolicy réellement appliquées, métriques du plan de contrôle, cluster
>   multi-nœuds).
> - **B — présenter l'autre implémentation** : le deck est alors cohérent, mais c'est
>   l'autre dépôt qu'il faut rendre, et ce dossier-ci (README, chart, questionnaires)
>   devient hors sujet.

---

## 2. Le plus coûteux : le deck annonce des limites que ce dépôt n'a plus

C'est le point le plus important de cette revue. Trois « limites assumées » présentées
en diapositives 9, 10 et 14 sont **résolues** dans ce dépôt. Les annoncer serait
abandonner des points sur des exigences explicitement notées par l'énoncé.

**2.1 « Le réseau de Docker Desktop n'applique pas les NetworkPolicies »** (diapo 9,
avec la capture 31 du test deny-all en preuve).
Dans ce dépôt, le cluster est créé avec `disableDefaultCNI: true` puis reçoit Calico,
précisément parce que le CNI par défaut accepte les NetworkPolicy sans les appliquer. Le
cloisonnement est vérifié empiriquement, flux par flux
([README §7](../README.md#cloisonnement-réseau)) :

```powershell
kubectl -n dotnetgigs exec deploy/web      -- timeout 5 bash -c "</dev/tcp/sql-data/1433"  # expire : refusé
kubectl -n dotnetgigs exec deploy/jobs-api -- timeout 5 bash -c "</dev/tcp/sql-data/1433"  # passe : autorisé
```

L'énoncé exige « au moins une NetworkPolicy ». Passer d'une politique non appliquée à
une politique prouvée est la différence entre une exigence manquée et une exigence
démontrée en direct.

**2.2 « Conteneurs exécutés en root »** (diapo 14).
Ce dépôt applique `capabilities: drop: ALL`, `allowPrivilegeEscalation: false` et une
exécution non-root — avec la difficulté qui en a découlé et sa solution (Redis et
RabbitMQ en `CrashLoopBackOff` faute de `CAP_CHOWN`, résolus par démarrage sous l'UID
applicatif + `fsGroup`). C'est une anecdote technique qui vaut mieux qu'une limite
avouée.

**2.3 « 4 cibles du plan de contrôle n'exposent leurs métriques que sur localhost »**
(notes de la diapo 10).
L'énoncé demande nommément « les métriques de travail du plan de contrôle ». Ce dépôt
les collecte : `kube-scheduler`, `kube-controller-manager` et etcd sont rendus
accessibles par `kubeadmConfigPatches` dans
[infra/kind/kind-cluster.yaml](../infra/kind/kind-cluster.yaml), et les 18 cibles
Prometheus sont `up`. Démonstration : `scheduler_schedule_attempts_total`,
`workqueue_adds_total`, `etcd_server_has_leader`.

**2.4 « Un seul nœud : pas de vraie haute disponibilité »** (diapo 14).
Ce dépôt tourne sur 3 nœuds, avec `podAntiAffinity` qui répartit les réplicas de `web`
et `jobs-api` sur des nœuds distincts, et des PodDisruptionBudget. La haute
disponibilité des **données** reste une limite réelle (SQL Server, Redis et RabbitMQ en
instance unique) : celle-là, il faut la garder.

---

## 3. Ce qui est juste et doit être conservé

La structure du deck est bonne et n'est pas à refaire :

- **Découpage en 4 parties pour 4 intervenants**, environ 5 minutes chacune : exactement
  le bon format pour 20 minutes, et cela montre au jury que chacun a une part technique.
- **Diapo 2 (déroulé)**, **diapo 3 (les 6 familles d'exigences)**, **diapo 12 (ce que
  nous avons vérifié)**, **diapo 13 (plan de démo chronométré)**, **diapo 14 (limites et
  prochaines étapes)** : cette ossature est la bonne, seul le contenu factuel doit être
  réaligné.
- **Diapo 4 — le parcours d'une candidature** est l'une des meilleures idées du deck, et
  elle est **exacte** y compris sur le point d'analyse délicat : « Web n'appelle que Jobs
  API et Identity API ; Applicants API est alimenté uniquement par RabbitMQ ». C'est
  précisément la divergence avec l'énoncé que ce dépôt documente aussi. À garder mot
  pour mot.
- **Annoncer les limites soi-même avant que la question soit posée** (note de la diapo 9)
  est la bonne tactique de soutenance. On change les limites, pas la tactique.
- **Multi-stage, image SQL Server réécrite, validation préalable en Docker Compose**
  (diapo 6) : conforme au dépôt sur le fond. Les Dockerfile fournis sont bien
  multi-stage (`sdk` pour compiler, `aspnet` pour exécuter), et les trois modifications
  de configuration du dépôt correspondent (mot de passe sorti de l'image, attente
  active, seed idempotent).
- **Helm sans contrôleur d'ingress** (diapo 11) : conforme à l'énoncé et au chart.
- **Valeurs de ressources web, 3 API et Redis** (diapo 8) : identiques au dépôt.

---

## 4. Corrections diapositive par diapositive (chemin A)

| Diapo | Ce que dit la diapo | Ce que fait ce dépôt | Action |
|---|---|---|---|
| 1 | « Soutenance du 11 janvier 2027 » | — | OK |
| 2 | « Intervenant 1 … 4 » | — | **Remplacer par les vrais prénoms** (la note du deck le demande déjà) |
| 3 | 6 familles d'exigences | — | OK |
| 4 | parcours de candidature, 7 composants | conforme | OK, à garder |
| 5 | schéma d'architecture (Traefik, 1 nœud) | `docs/architecture.svg` (nginx, 3 nœuds, ns `dotnetgigs`) | **Remplacer l'image** par `docs/architecture.png` |
| 6 | tags `web-v1`, `jobs-v1`, `sql-v2` | `dotnetgigs/<service>:1.0.0` | Corriger les tags ; ajouter **pourquoi pas `latest`** (Kubernetes force `imagePullPolicy: Always`, incompatible avec les images locales de kind) |
| 7 | « 7 Deployments », « Recreate », namespace `appscore`, volumes SQL 10Gi / RabbitMQ 2Gi / Redis 1Gi, ConfigMap pour les adresses d'API | **4 Deployments + 3 StatefulSets**, ns `dotnetgigs`, SQL **8Gi** / RabbitMQ 2Gi / Redis **2Gi**, Secret avec **chaînes de connexion complètes** | **Refaire la diapo** : StatefulSet (identité stable + PVC par réplica), 31 ressources, et pourquoi le Secret porte les chaînes entières (Kubernetes ne sait pas interpoler un Secret au milieu d'une variable d'environnement) |
| 8 | SQL « 1 / 2 CPU, 2Gi / 4Gi » ; HPA « web 1 → 3 → 2 » ; « sur un seul nœud l'affinité est toujours respectée » | SQL **500m / 1500m, 2Gi / 3Gi** ; HPA **jobs-api 2 → 3 → 4, min 2 / max 5** ; **3 nœuds**, affinité + anti-affinité réellement discriminantes | Corriger le tableau SQL ; **refaire le bloc HPA** avec le tableau de mesures (89 % → 3 réplicas à t+40 s, 79 % → 4 à t+280 s) ; expliquer **pourquoi le HPA n'est pas sur `web`** (demande imposée de 4m contre ~3m consommés au repos = 75 %, le HPA serait collé à `maxReplicas`) ; ajouter l'**anti-affinité** et le **PodDisruptionBudget** |
| 9 | Traefik ; « ServiceAccount dédié **sans aucun droit** » ; « 6 flux autorisés » ; **limite** NetworkPolicy non appliquées | ingress-nginx ; Role **`get`/`list`/`watch` sur une seule ConfigMap nommée** + `automountServiceAccountToken: false` sur les autres ; **7 NetworkPolicy** (refus par défaut + 5 flux + supervision) ; **appliquées par Calico et prouvées** | **Diapo la plus à refaire** : supprimer la limite (§2.1), corriger l'ingress et le RBAC, ajouter le durcissement des conteneurs (§2.2) et le fait que les sondes du kubelet passent malgré le refus par défaut |
| 10 | Grafana + dashboard ; Elasticsearch HTTPS + mot de passe ; limite des 4 cibles | **Prometheus + Grafana** (ajoutés au dépôt, tableau de bord versionné en JSON) ; ES **7.17.28 en HTTP sans auth** ; **18 cibles `up`** dont le plan de contrôle | **Grafana : conforme, à garder** — préciser que le tableau de bord est *versionné dans le dépôt* et Grafana *sans état* ; supprimer la limite (§2.3) ; nommer les **4 familles de métriques** exigées et la distinction **metrics-server ≠ kube-state-metrics** ; corriger la configuration Elasticsearch |
| 11 | `helm upgrade --install dotnetgigs helm/dotnetgigs -n appscore` ; « révision 4 » ; `--take-ownership` ; « Secrets créés hors du chart » | `charts/dotnetgigs`, `-n dotnetgigs`, `-f values-kind.yaml` ; le Secret SQL **est** dans le chart, seul le **Secret TLS** est créé hors chart par script | Corriger la commande ; retirer `--take-ownership` et la révision 4 (spécifiques à l'autre implémentation) ; préciser « clé privée TLS jamais versionnée » au lieu de « Secrets hors du chart » ; ajouter **`values-kind` / `values-aks`** comme preuve d'adaptabilité |
| 12 | 9 vérifications, « captures dans `docs/preuves` » | dossier **absent** de ce dépôt ; les mesures sont dans le README | **Refaire les captures** sur ce cluster, ou renvoyer aux tableaux de mesures du README. Ajouter la vérification **NetworkPolicy** et **plan de contrôle** |
| 13 | démo : Grafana puis Kibana | Prometheus + **Grafana** + Kibana | Garder Grafana (`localhost:3000`, `admin` / `dotnetgigs`) et ajouter Prometheus → Targets ; ajouter **la preuve du cloisonnement** et **`auth can-i`** (10 s chacune, très payantes) ; URL `https://dotnetgigs.localhost:8443` |
| 14 | 5 limites dont 3 obsolètes | voir §2 | **Remplacer** par les limites réelles : certificat auto-signé, Secrets en base64 dans etcd, pas de restriction d'egress, SQL/Redis/RabbitMQ en instance unique, Elasticsearch single-node sans auth, pas de CI/CD, .NET Core 2.1 hors support |
| 15 | `github.com/dholkawalam4-cmd/dotnetgigs-k8s` | ce dossier **n'est pas un dépôt Git** | Trancher quel dépôt est rendu, puis mettre **l'URL réelle du rendu** |

---

## 5. Exigences de l'énoncé couvertes par le dépôt mais absentes du deck

À ajouter, parce que ce sont des points notés que le deck laisse sur la table :

1. **Le cluster de production AKS.** L'énoncé demande « AKS ou en local ». Le deck ne
   place Azure qu'en « prochaines étapes », alors que le dépôt contient
   `values-aks.yaml` et la procédure complète (`az aks create --network-policy calico`,
   étiquetage des nœuds, `nip.io`). C'est l'argument le plus fort de la partie Helm :
   *même chart, deux environnements, un fichier de values qui change*.
2. **Le renommage RFC 1035** (`jobs.api` → `jobs-api`) : un détail qui montre qu'on a
   compris les contraintes de nommage des Services, et qui explique les écarts avec
   l'énoncé.
3. **Les trois sondes distinguées** (démarrage / préparation / vivacité) et surtout
   **pourquoi la vivacité est en TCP** : une sonde HTTP tuerait un pod `web` sain quand
   une dépendance ralentit.
4. **Le rôle fonctionnel des étiquettes** : elles pilotent les sélecteurs de Services,
   les NetworkPolicy, l'affinité et les filtres Kibana. L'énoncé insiste sur
   l'étiquetage ; le deck n'en dit qu'une ligne (« labels `app:` partout »).
5. **Le filtre d'erreurs Kibana versionné** en NDJSON
   ([infra/logging/kibana-saved-objects.ndjson](../infra/logging/kibana-saved-objects.ndjson))
   et réimportable : le tableau de bord fait partie du livrable, il n'a pas été cliqué
   la veille.
6. **Le bug de démarrage d'`identity-api`** (crash 139 sur RabbitMQ non prêt, seul
   service sans `restart: always` en compose) : la meilleure illustration en une
   diapositive de ce qu'apporte un orchestrateur.
7. **Les deux pièges du test de charge** (308 sur une cible HTTP, `-H "Host:"` ignoré
   en Go) : à garder en réserve pour les questions, pas forcément en diapositive.

---

## 6. Ce qu'il faut faire, dans l'ordre

1. **Trancher** : quelle implémentation est rendue ? (§1) Tout le reste en dépend.
2. Si c'est ce dépôt : **initialiser le dépôt Git** et le pousser — il ne l'est pas
   encore, et l'énoncé exige un rendu Git sur un seul compte du groupe.
3. **Compléter `AUTHORS.TXT`** : nom de groupe, section, et le bloc « À COMPLÉTER » des
   responsabilités effectives.
4. Appliquer les corrections du tableau §4, en commençant par les diapositives **9, 10
   et 14** : ce sont elles qui coûtent des points en l'état.
5. **Remplacer le schéma de la diapo 5** par `docs/architecture.png`.
6. **Refaire les captures de preuve** sur ce cluster (diapo 12), ou renvoyer aux
   tableaux de mesures du README.
7. Remplacer « Intervenant 1 … 4 » par les prénoms, et répéter la démo de la diapo 13
   chronomètre en main.

---

### Rappel des deux documents de révision

- [questionnaire-comprehension.md](questionnaire-comprehension.md) — questions/réponses
  sur l'ensemble du projet.
- [questionnaire-soutenance.md](questionnaire-soutenance.md) — questions de jury avec les
  preuves à montrer.

Les deux couvrent Grafana depuis son ajout au dépôt (section G du premier, questions 7.6
à 7.10 du second).

Les deux décrivent **ce dépôt**. Si le chemin B est retenu (présenter l'autre
implémentation), ils devront être réécrits en conséquence.
