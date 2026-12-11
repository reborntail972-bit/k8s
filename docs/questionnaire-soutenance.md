# Questions de jury — préparation de la soutenance

Soutenance : **11 janvier 2027**, 20 minutes de présentation suivies d'un échange de
questions avec l'enseignant (qui joue aussi le rôle du développeur des applications).

Ce document liste les questions qu'un jury pose le plus probablement sur ce projet,
avec, pour chacune, **la réponse à tenir** et, quand c'est possible, **la preuve à
montrer à l'écran**. Les questions marquées ⚠ sont des pièges : elles portent sur des
points où un groupe qui a copié des tutoriels se trompe.

Préparation minimale avant de passer : cluster déjà démarré et tous les pods `Ready`
(5 à 10 min de démarrage), port-forwards de Prometheus, **Grafana** et Kibana déjà
ouverts, et un onglet navigateur sur `https://dotnetgigs.localhost:8443`.

Sommaire : [1. Ouverture](#1--ouverture-et-démarche) · [2. Architecture](#2--architecture-et-analyse-du-besoin) ·
[3. Conteneurs](#3--conteneurisation-et-registre) · [4. Kubernetes](#4--objets-kubernetes-et-dimensionnement) ·
[5. Scalabilité](#5--scalabilité-et-haute-disponibilité) · [6. Réseau & sécurité](#6--réseau-et-sécurité) ·
[7. Observabilité](#7--supervision-et-logs) · [8. Helm](#8--helm-et-reproductibilité) ·
[9. Pièges](#9--questions-pièges) · [10. Démo live](#10--demandes-de-démonstration-en-direct) ·
[11. Individuel](#11--questions-individuelles) · [12. Recul](#12--questions-de-recul)

---

## 1 — Ouverture et démarche

**1.1 Présentez le projet en deux minutes.**
Déploiement de la plateforme DotNetGigs — une application web MVC, trois microservices
REST .NET Core, SQL Server, Redis et RabbitMQ — sur Kubernetes. Sept composants, cinq
images construites, un chart Helm de 31 ressources, déployable à l'identique sur un
cluster kind à 3 nœuds et sur AKS. Un seul point d'entrée public en HTTPS, cloisonnement
réseau par refus par défaut, supervision Prometheus avec les quatre familles de
métriques exigées, journalisation centralisée EFK avec tableau de bord Kibana, et
autoscaling démontré sous charge.

**1.2 Comment avez-vous commencé ?**
Par l'analyse du `docker-compose.yml` fourni pour les liaisons et les variables
d'environnement, puis par la **lecture du code C#** pour vérifier ces liaisons. C'est
ce second temps qui a révélé que l'énoncé décrit un flux `web → applicants.api` qui
n'existe pas dans le code (voir 2.2).

**1.3 Comment le travail a-t-il été réparti ?**
Quatre lots techniques, chacun avec sa part de documentation : conteneurisation et
images + registre privé (Murtaza) ; chart Helm, ressources, affinité, sondes (Jessie) ;
cluster, CNI, ingress HTTPS, sécurité, HPA (Anthony) ; supervision Prometheus et pile
EFK (Danièle). En commun : cartographie des dépendances, revue croisée des manifestes,
tests de bout en bout. Détail dans [AUTHORS.TXT](../AUTHORS.TXT).

> ⚠ **À faire avant le rendu** : `AUTHORS.TXT` contient encore le nom de groupe, la
> section et la mention « À COMPLÉTER » sur les responsabilités. Un jury qui ouvre ce
> fichier le verra immédiatement, et l'énoncé l'exige nommément.

---

## 2 — Architecture et analyse du besoin

**2.1 Montrez-moi votre schéma d'architecture et expliquez les flux.**
`docs/architecture.svg`. Flux externe : navigateur → HTTPS → ingress-nginx (namespace
`ingress-nginx`) → `web`. Flux internes : `web` → `jobs-api` et `identity-api` en HTTP ;
`jobs-api` → `applicants-api` en AMQP via RabbitMQ ; `jobs-api` et `applicants-api` →
`sql-data` en TDS 1433 ; `identity-api` → `user-data` (Redis) en 6379. Rien d'autre
n'est autorisé.

**2.2 ⚠ Votre schéma ne montre pas `web` appelant `applicants.api`. L'énoncé le
demandait. Vous avez oublié ?**
Non, c'est un choix justifié par le code. `Web/Services/` ne contient que
`JobService.cs` et `IdentityService.cs` : il n'existe aucun client HTTP vers
`applicants-api`, et la configuration de `web` ne connaît que `JobsApiUrl` et
`IdentityApiUrl`. La relation entre les deux existe bien, mais elle est **asynchrone** :
lors d'une candidature, `jobs-api` publie un événement sur RabbitMQ
([Jobs.Api/Startup.cs:38](../appscore/Services/Jobs.Api/Startup.cs#L38)) que
`applicants-api` consomme. Ouvrir un flux HTTP `web → applicants-api` aurait été une
autorisation réseau sans usage, donc une faiblesse gratuite. La NetworkPolicy le refuse
explicitement, et c'est documenté dans le chart et dans le README.

**2.3 Pourquoi `applicants-api` existe-t-il alors, s'il ne reçoit aucun appel HTTP ?**
Il est **consommateur d'événements** et propriétaire de la base des candidats. Son API
REST reste disponible (elle sert de sonde et d'accès de diagnostic par port-forward),
mais aucun autre service du cluster n'a besoin de l'appeler.

**2.4 Pourquoi avoir renommé les services ?**
Un nom de Service Kubernetes suit la RFC 1035 et ne peut pas contenir de point.
`jobs.api` devient `jobs-api`, `sql.data` → `sql-data`, etc. Comme les applications
résolvent leurs dépendances par DNS, le chart surcharge les variables d'environnement
correspondantes.

**2.5 Vous avez modifié le code fourni ?**
Aucune ligne de C#. Trois modifications de **configuration**, autorisées par l'énoncé :
sortir le mot de passe SQL de l'image (il était lisible par `docker history`), rendre le
script de seed idempotent avec attente active du moteur (le `sleep 25` d'origine échoue
sur machine chargée, et un redémarrage de pod rejouait les `CREATE DATABASE`), et
ajouter des healthchecks au `docker-compose.yml`.

---

## 3 — Conteneurisation et registre

**3.1 Combien d'images, et pourquoi pas sept ?**
Cinq construites. Redis et RabbitMQ utilisent les images officielles : les reconstruire
n'apporterait aucune valeur et ajouterait une surface de maintenance.

**3.2 Pourquoi l'image `aspnet` et non `sdk` ?**
`aspnet` ne contient que le runtime : image nettement plus petite et surface d'attaque
réduite. Le SDK n'a sa place que dans une étape de build.

**3.3 ⚠ Vos images sont taguées `1.0.0` et non `latest`. Pourquoi ?**
Parce qu'avec `latest`, Kubernetes force `imagePullPolicy: Always` : le kubelet irait
toujours interroger le registre et ignorerait les images chargées localement dans kind —
`ImagePullBackOff` systématique en local. Un tag immuable est de toute façon la bonne
pratique : il rend un déploiement reproductible et un `rollback` déterministe.

**3.4 Votre dépôt d'images est-il bien privé ? Prouvez-le.**
Oui : dépôt Docker Hub basculé en privé depuis l'interface (un `docker push` crée le
dépôt en **public** par défaut — c'est un piège, et `push-images.ps1` le rappelle en fin
d'exécution). Preuve côté cluster : sans le Secret de tirage, les pods restent en
`ImagePullBackOff`.
```powershell
kubectl -n dotnetgigs get secret                       # le secret dockerconfigjson
kubectl -n dotnetgigs get deploy web -o jsonpath='{.spec.template.spec.imagePullSecrets}'
```

**3.5 Comment feriez-vous sur Azure plutôt que Docker Hub ?**
Azure Container Registry, attaché au cluster par `az aks update --attach-acr`. Le Secret
de tirage devient inutile : l'identité managée du cluster obtient le rôle `AcrPull`.
C'est plus sûr qu'un mot de passe de compte stocké dans un Secret.

---

## 4 — Objets Kubernetes et dimensionnement

**4.1 Quels objets votre chart crée-t-il ?**
Deployments (4 microservices), StatefulSets (SQL Server, Redis, RabbitMQ) avec leurs
PVC, Services ClusterIP, un Secret, un Ingress, un HPA, sept NetworkPolicy, des
PodDisruptionBudget, un ServiceAccount + Role + RoleBinding. Au total 31 ressources.
```powershell
kubectl -n dotnetgigs get all,ingress,networkpolicy,pdb,secret,sa
```

**4.2 Pourquoi StatefulSet pour la base et pas Deployment ?**
Identité réseau et stockage stables : `sql-data-0` garde son PVC à travers les
redémarrages, et l'ordre de création/suppression est déterministe. Un Deployment peut
remplacer un pod par un autre nom et ne garantit pas l'association à un volume donné.

**4.3 Que se passe-t-il si le pod SQL Server est supprimé ?**
Le StatefulSet en recrée un avec la même identité, qui rattache le même PVC : les
données sont conservées. Pendant ce temps, les sondes de préparation de `jobs-api` et
`applicants-api` échouent, donc ces pods sortent de leurs Services au lieu de renvoyer
des erreurs. Le seed étant idempotent, le redémarrage ne casse rien.

**4.4 Vous avez respecté les ressources imposées ? Même la demande de 4m pour `web` ?**
Oui, à l'identique pour les cinq composants listés par l'énoncé, en ajoutant une limite
de **stockage éphémère** puisque l'énoncé demande aussi une limite de disque. La demande
de 4m pour `web` a une conséquence que nous avons mesurée et documentée : elle rend un
HPA sur `web` ininterprétable (voir 5.2).
```powershell
kubectl -n dotnetgigs get deploy web -o jsonpath='{.spec.template.spec.containers[0].resources}'
```

**4.5 Que se passe-t-il si un pod dépasse sa limite mémoire ? Sa limite CPU ?**
Mémoire : le conteneur est **tué** (OOMKilled) puis redémarré — la mémoire n'est pas
compressible. CPU : le processus est **throttlé**, ralenti mais pas tué.

**4.6 Montrez vos règles d'affinité et expliquez les poids.**
```powershell
kubectl -n dotnetgigs get pods -o custom-columns=POD:.metadata.name,NOEUD:.spec.nodeName --sort-by=.spec.nodeName
```
Trois mécanismes : `podAffinity` pour co-localiser les pods qui échangent beaucoup
(trafic intra-nœud), `nodeAffinity` pour router les microservices vers `role=apps` et
les composants avec état vers `role=data`, `podAntiAffinity` pour répartir les réplicas
d'un même service. Les poids (`colocate: 80`, `spread: 50`, `nodeRole: 30`) hiérarchisent
ces objectifs quand ils se contredisent.

**4.7 ⚠ Pourquoi des affinités « préférées » et non « obligatoires » ? N'est-ce pas plus
faible ?**
Sur trois nœuds, des règles obligatoires sont **insatisfiables** : `web` doit être avec
`jobs-api`, qui doit être avec `sql-data`, lui-même contraint sur le nœud `data` — le
scheduler ne trouve aucun placement et les pods restent `Pending`. Une règle qui
empêche le déploiement ne protège rien. Les préférences avec poids obtiennent le même
placement en pratique, tout en laissant le cluster fonctionner en cas de panne de nœud.

**4.8 Comment garantissez-vous le redémarrage automatique des pods ?**
`restartPolicy: Always` (valeur par défaut sous Deployment/StatefulSet) : le kubelet
relance le conteneur avec un back-off exponentiel ; si le pod entier disparaît, le
contrôleur en recrée un pour maintenir le nombre de réplicas.
```powershell
kubectl -n dotnetgigs delete pod -l app.kubernetes.io/component=jobs-api  # il revient
```

---

## 5 — Scalabilité et haute disponibilité

**5.1 Montrez votre HPA et faites-le monter.**
```powershell
kubectl -n dotnetgigs get hpa
.\scripts\load-test.ps1 -Context kind-dotnetgigs -Workers 3 -Duration 420s
kubectl -n dotnetgigs get hpa -w
```
Cible 70 % d'utilisation CPU sur `jobs-api`, `minReplicas: 2`, `maxReplicas: 5`. Mesures
du cluster de référence : 2 → 3 réplicas à t+40 s (89 %), 3 → 4 à t+280 s (79 %),
stabilisation à 4.

**5.2 ⚠ Pourquoi le HPA n'est-il pas sur `web`, comme le suggère l'énoncé ?**
Mesure à l'appui : un pod `web` consomme ~3m de CPU **au repos**, pour une demande
imposée de 4m — soit déjà ~75 % d'utilisation, au-dessus de la cible de 70 %. Un HPA sur
`web` serait collé à `maxReplicas` en permanence, sans aucun rapport avec la charge
réelle : une démonstration qui ne démontre rien. Plutôt que de modifier une valeur
imposée par l'énoncé, le HPA est placé sur `jobs-api` (demande 500m, ~0 % au repos). La
chaîne reste complète : la charge est envoyée sur l'URL publique HTTPS, `web` appelle
`jobs-api` à chaque page d'accueil, et c'est bien `jobs-api` qui scale. Il reste
activable sur `web` par `--set microservices.web.hpa.enabled=true`.

**5.3 Sur quelle base le HPA calcule-t-il son pourcentage ?**
Consommation réelle (metrics-server) divisée par la **demande** CPU du conteneur,
moyennée sur les pods prêts. C'est pourquoi une `requests.cpu` irréaliste faussait
complètement le HPA de `web` : c'est le dénominateur.

**5.4 Pourquoi une fenêtre de stabilisation de 300 s à la descente et 0 à la montée ?**
Monter doit être immédiat : on absorbe un pic. Descendre doit être prudent : sans
amortissement, une charge irrégulière crée et détruit des pods en boucle, avec un coût
de démarrage à chaque fois.

**5.5 Que se passe-t-il si un nœud tombe ?**
Les pods du nœud sont recréés ailleurs par leurs contrôleurs. L'anti-affinité ayant
réparti les réplicas de `web` et `jobs-api` sur des nœuds distincts, le service reste
disponible pendant la reprogrammation. Les composants avec état (SQL Server, Redis,
RabbitMQ) sont mono-réplica : c'est une limite assumée, qui demanderait en production
une base managée.

**5.6 À quoi sert votre PodDisruptionBudget ?**
À protéger des perturbations **volontaires** : lors d'un `kubectl drain` ou d'une mise à
jour de nœud, Kubernetes refuse d'évincer un pod si cela ferait tomber le service sous
`minAvailable: 1`. Il ne protège pas d'un crash.

---

## 6 — Réseau et sécurité

**6.1 Qu'est-ce qui est accessible depuis l'extérieur ?**
`web` uniquement, en HTTPS. Les six autres composants sont en `ClusterIP` sans règle
d'Ingress.
```powershell
kubectl -n dotnetgigs get svc      # aucun LoadBalancer, aucun NodePort
kubectl -n dotnetgigs get ingress  # une seule règle, vers web
```

**6.2 Montrez que le HTTP est refusé.**
```powershell
curl.exe -k -I --resolve dotnetgigs.localhost:8000:127.0.0.1 http://dotnetgigs.localhost:8000/
# HTTP/1.1 308 Permanent Redirect → https://
```
Obtenu par les annotations `ssl-redirect` / `force-ssl-redirect` de l'Ingress.

**6.3 Votre certificat est auto-signé : le navigateur proteste.**
C'est attendu et explicitement prévu par l'énoncé. Le certificat porte un **SAN**
(obligatoire depuis 2017, sans quoi navigateurs et `curl` le rejettent même en
acceptant l'autorité). En production, cert-manager émettrait un certificat Let's Encrypt
sans changer une ligne du chart : seule l'annotation d'issuer s'ajoute.

**6.4 Où est stockée la clé privée ? Pas dans Git, j'espère ?**
Non. Elle est générée hors du dépôt par `generate-tls-cert.ps1`, qui crée directement le
Secret TLS dans le cluster. Le chart sait créer ce Secret depuis les values, mais ce mode
est désactivé par défaut précisément pour ne pas inciter à committer une clé.

**6.5 Montrez vos NetworkPolicy et prouvez qu'elles bloquent.**
```powershell
kubectl -n dotnetgigs get networkpolicies
# DOIT expirer (code 124) : web n'a pas le droit de joindre la base
kubectl -n dotnetgigs exec deploy/web -- timeout 5 bash -c "</dev/tcp/sql-data/1433"
# DOIT réussir
kubectl -n dotnetgigs exec deploy/jobs-api -- timeout 5 bash -c "</dev/tcp/sql-data/1433"
```
Un flux refusé expire au lieu d'être rejeté : Calico ignore silencieusement les paquets.

**6.6 ⚠ Comment savez-vous que vos NetworkPolicy ne sont pas purement décoratives ?**
Parce qu'une NetworkPolicy n'est appliquée que si le CNI l'implémente, et que
**kindnet** — le CNI par défaut de kind — les accepte sans jamais les appliquer. Le
cluster est donc créé avec `disableDefaultCNI: true` puis reçoit **Calico** ; sur AKS,
l'équivalent est `--network-policy calico` à la création. Et nous ne nous contentons pas
de la théorie : le test de connexion ci-dessus le vérifie empiriquement.
```powershell
kubectl -n kube-system get pods | Select-String calico
```

**6.7 Avec un refus par défaut en entrée, pourquoi les sondes fonctionnent-elles encore ?**
Parce que les sondes viennent du **kubelet du nœud**, pas d'un pod : Calico autorise le
trafic d'un nœud vers ses pods locaux. C'est aussi pourquoi une politique
`allow-monitoring` a été nécessaire pour Prometheus et la collecte de logs, qui eux
viennent bien de pods.

**6.8 ⚠ Vous ne filtrez pas l'egress. Pourquoi ?**
Choix assumé et documenté. Restreindre l'egress impose d'autoriser explicitement
kube-dns et chaque flux sortant ; une règle manquante casse **silencieusement** la
résolution DNS de tout le namespace. Le bénéfice réel sur un cluster de projet était
faible au regard du risque de panne difficile à diagnostiquer. En production, on le
ferait, mais en commençant par une politique d'egress autorisant kube-dns, puis service
par service, avec des tests.

**6.9 Montrez votre RBAC et prouvez qu'il est restreint.**
```powershell
kubectl -n dotnetgigs get sa,role,rolebinding
kubectl auth can-i --as=system:serviceaccount:dotnetgigs:identity-api get configmaps -n dotnetgigs  # yes
kubectl auth can-i --as=system:serviceaccount:dotnetgigs:identity-api get secrets    -n dotnetgigs  # no
kubectl auth can-i --as=system:serviceaccount:dotnetgigs:identity-api list pods      -n dotnetgigs  # no
```
`identity-api` a un ServiceAccount dédié dont le Role autorise `get`/`list`/`watch` sur
**une seule ConfigMap nommée**. Les trois autres microservices n'ont pas de jeton du
tout : `automountServiceAccountToken: false`, puisqu'ils n'appellent jamais l'API
Kubernetes. Retirer un jeton inutile est aussi important que restreindre un Role.

**6.10 Vos Secrets sont-ils chiffrés ?**
Non : un Secret Kubernetes est encodé en base64 dans etcd, pas chiffré par défaut. Son
apport ici est réel mais limité — le mot de passe n'apparaît dans aucun manifeste de
Deployment et peut être protégé par RBAC. Une vraie protection demande le chiffrement
au repos côté API server, ou un coffre externe (Azure Key Vault via le CSI driver).
C'est la limite que nous assumons et qui figure dans le README.

**6.11 Pourquoi les chaînes de connexion complètes sont-elles dans le Secret, et pas
seulement le mot de passe ?**
Parce que Kubernetes ne sait pas interpoler un Secret **au milieu** d'une variable
d'environnement : une variable vient soit entièrement d'un littéral, soit entièrement
d'une clé de Secret. Assembler la chaîne dans le template et la stocker dans le Secret
est la seule façon de ne jamais faire apparaître le mot de passe dans un Deployment.

**6.12 Qu'avez-vous durci au niveau des conteneurs ?**
`capabilities: drop: ALL`, `allowPrivilegeEscalation: false`, exécution en non-root.
Conséquence concrète : sans `CAP_CHOWN`, les entrypoints de Redis et RabbitMQ échouaient
à chowner leur répertoire de données et bouclaient en `CrashLoopBackOff`. La solution
n'a pas été de rendre la capability, mais de démarrer directement sous l'UID applicatif
et de laisser `fsGroup` faire ajuster le volume par le kubelet.

---

## 7 — Supervision et logs

**7.1 Montrez Prometheus et vos cibles.**
```powershell
kubectl -n monitoring port-forward svc/prometheus-server 9090:80
# http://localhost:9090 → Status > Targets : 18 cibles up
```

**7.2 L'énoncé demandait quatre familles de métriques. Où sont-elles ?**
État du cluster → **kube-state-metrics** ; ressources des nœuds → **node-exporter**
(×3) ; ressources des pods → **cadvisor** (×3) ; travail du plan de contrôle →
**apiserver, kube-scheduler, kube-controller-manager, etcd**.

**7.3 ⚠ Comment avez-vous réussi à collecter les métriques du plan de contrôle ?**
C'est le point le moins évident de l'exigence : `kube-scheduler`,
`kube-controller-manager` et etcd n'écoutent que sur `127.0.0.1`, donc sont injoignables
depuis un pod. Des `kubeadmConfigPatches` dans
[infra/kind/kind-cluster.yaml](../infra/kind/kind-cluster.yaml) les font écouter sur
toutes les interfaces du nœud. Démonstration : `scheduler_schedule_attempts_total`,
`workqueue_adds_total`, `etcd_server_has_leader`.

**7.4 Et sur AKS ?**
Ces trois cibles resteront `down` : le plan de contrôle est opéré par Azure et n'est pas
exposé aux clients. Azure fournit ces métriques par Azure Monitor. Nous l'avons
documenté plutôt que de laisser croire à une panne.

**7.5 ⚠ Vous avez installé metrics-server ET kube-state-metrics : ce n'est pas
redondant ?**
Non, ils ne mesurent pas la même chose. `metrics-server` fournit la **consommation**
CPU/mémoire instantanée — il alimente `kubectl top` et le HPA, et ne stocke rien.
`kube-state-metrics` expose l'**état des objets** Kubernetes : réplicas souhaités contre
disponibles, redémarrages, pods en attente, état des PVC. L'énoncé demande explicitement
les deux.

**7.6 L'énoncé ne demandait pas Grafana. Pourquoi l'avoir ajouté ?**
Parce que l'exigence et l'usage ne sont pas la même chose. L'exigence — « données
affichées dans un Prometheus » — est satisfaite par le serveur Prometheus, qui reste
notre source de vérité et nos 18 cibles de collecte. Mais son interface affiche **une
requête à la fois** : pour montrer l'état de la plateforme, il faudrait saisir sept
requêtes PromQL à la suite. Le tableau de bord Grafana donne la même information d'un
seul coup d'œil, ce qui est décisif dans une soutenance de 20 minutes. Coût assumé :
~446 Mio de mémoire, et `deploy-observability.ps1 -SkipGrafana` permet de s'en passer
sur une machine contrainte sans rien perdre de l'exigence.

**7.7 Montrez le tableau de bord.**
```powershell
kubectl -n monitoring port-forward svc/grafana 3000:80
# http://localhost:3000  —  admin / dotnetgigs
```
Cinq blocs : état de la plateforme · ressources par pod · consommation en % de la
demande CPU et de la limite mémoire · disponibilité et autoscaling · nœuds et plan de
contrôle. Le panneau **« CPU en % de la demande »** est le plus parlant : c'est le calcul
exact du HPA, avec la ligne de cible à 70 % — il montre visuellement pourquoi un HPA sur
`web` (demande imposée de 4m) serait ininterprétable.

**7.8 ⚠ Votre Grafana n'a pas de volume persistant. Vous perdez vos tableaux de bord à
chaque redémarrage ?**
Non, et c'est volontaire. La source de données et le tableau de bord sont **provisionnés
au démarrage depuis le dépôt** : un cluster vierge retrouve exactement la même vue sans
rien restaurer. Le tableau de bord est du **code versionné**
([infra/monitoring/grafana-dashboard-dotnetgigs.json](../infra/monitoring/grafana-dashboard-dotnetgigs.json)),
chargé via une ConfigMap étiquetée `grafana_dashboard=1` que surveille un conteneur
annexe. La contrepartie, assumée : un panneau créé à la main dans l'interface est perdu
au redémarrage du pod — pour le garder, on l'exporte en JSON et on le commite. C'est la
même logique que le chart Helm : rien d'important ne vit uniquement dans le cluster.

**7.9 Quels droits avez-vous donnés à Grafana ?**
Le conteneur annexe ne lit que les ConfigMap de son propre namespace :
`rbac.namespaced: true` fait créer un **Role + RoleBinding** dans `monitoring`, aucun
ClusterRole. Preuve au rendu du chart : les objets générés sont un ServiceAccount, un
Secret, trois ConfigMap, un Role, un RoleBinding, un Service et un Deployment — et aucun
PersistentVolumeClaim.

**7.10 Pourquoi le chart Grafana vient-il d'un dépôt « community » ?**
Parce que le chart historique `grafana/grafana` est marqué `deprecated: true` depuis sa
version 10.5.x. Nous utilisons `grafana-community/grafana` épinglé en **15.0.0**
(Grafana 13.4.0), comme les autres charts du projet dont les versions sont figées pour
que le déploiement soit reproductible le jour de la soutenance.

**7.11 Montrez votre tableau de bord de logs.**
```powershell
kubectl -n logging port-forward svc/kibana-kibana 5601:5601
# http://localhost:5601/app/dashboards → "DotNetGigs - Logs applicatifs"
```
Volume par service, répartition par niveau, flux chronologique, panneau d'erreurs. Les
objets sont **versionnés** dans
[infra/logging/kibana-saved-objects.ndjson](../infra/logging/kibana-saved-objects.ndjson)
et réimportables sur un cluster vierge : le tableau de bord fait partie du livrable, il
n'a pas été cliqué à la main le jour de la démo.

**7.12 Trouvez-moi les erreurs de `web` sur la dernière heure.**
Recherche sauvegardée « Erreurs applicatives (level=ERROR / HTTP 5xx) », ou en KQL :
```
kubernetes.labels.app_kubernetes_io/component : "web" and level : ("ERROR" or "CRITICAL")
```
avec le sélecteur de période sur « Last 1 hour ».

**7.13 EFK ou ELK ? Justifiez.**
EFK, avec **Fluent Bit** comme collecteur : ~40 Mio de RAM par nœud, contre 200–500 Mio
pour Fluentd et davantage pour Logstash, pour le besoin exact du projet (lire des
fichiers de logs, parser, enrichir avec les métadonnées Kubernetes, envoyer à
Elasticsearch). Sur un cluster local à 12 Go, c'est ce qui rend la pile tenable à côté
de SQL Server.

**7.14 Pourquoi un DaemonSet pour Fluent Bit ?**
Parce que les fichiers de logs des conteneurs sont **locaux à chaque nœud** : il faut
exactement un collecteur par nœud, y compris sur tout nœud ajouté plus tard.

**7.15 ⚠ Vos logs étaient tous en `INFO` au début. Qu'est-ce qui se passait ?**
ASP.NET Core colore le niveau avec des séquences d'échappement ANSI : la ligne réelle
est `\x1b[41m\x1b[30mfail\x1b[39m...: Logger[0]`, donc un parseur naïf ne voit jamais
`fail`. Le parseur Fluent Bit les absorbe désormais et extrait `level`. À noter :
`Logging__Console__DisableColors` ne sert à rien en ASP.NET Core 2.1 — la liaison des
options de fournisseur depuis la configuration n'existe qu'à partir de .NET Core 3.0.
Deuxième cause voisine : les `appsettings.json` livrés fixent le niveau à `Warning` ; le
chart le passe à `Information` via `logLevel`.

---

## 8 — Helm et reproductibilité

**8.1 Votre chart contient-il le contrôleur d'ingress ?**
Non — l'énoncé l'interdit explicitement. Le chart crée la **ressource** Ingress ; le
**contrôleur** ingress-nginx est un prérequis du cluster, installé une fois par
`bootstrap-cluster.ps1`. C'est aussi la bonne séparation : un contrôleur est une
infrastructure partagée entre applications.

**8.2 Que faut-il taper pour déployer sur un cluster totalement vierge ?**
Les six étapes de la section « Démarrage rapide » du README : créer le cluster →
`bootstrap-cluster.ps1` → images → `generate-tls-cert.ps1` → `helm upgrade --install`
avec les values de l'environnement → `deploy-observability.ps1`. Pour AKS, on remplace
`values-kind.yaml` par `values-aks.yaml`, l'hôte et le registre.

**8.3 Combien de différences entre votre cluster local et AKS ?**
Les templates sont identiques. Changent uniquement : l'hôte d'ingress, le registre
d'images, et le dimensionnement/StorageClass — tout dans un fichier de values. C'est
exactement l'exigence « automatiser le déploiement sur d'autres clusters ».

**8.4 Comment avez-vous évité de dupliquer quatre fois le même Deployment ?**
Un seul template boucle sur `.Values.microservices`
([microservices.yaml](../charts/dotnetgigs/templates/microservices.yaml)), et
`_helpers.tpl` centralise les étiquettes, la résolution d'image et la génération des
blocs d'affinité. Ajouter un microservice, c'est ajouter un bloc de values. Bénéfice
réel : aucune divergence possible entre services sur les sondes, la sécurité ou les
étiquettes.

**8.5 Comment validez-vous le chart avant de l'appliquer ?**
```powershell
helm lint charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml
helm template dotnetgigs charts/dotnetgigs -f charts/dotnetgigs/values-kind.yaml |
  kubectl apply -f - --dry-run=server -n dotnetgigs
```
`helm lint` vérifie la structure du chart ; `--dry-run=server` fait valider les
manifestes par l'API server réel — versions d'API, schémas, admission.

**8.6 Comment revenez-vous en arrière après un déploiement raté ?**
`helm history dotnetgigs -n dotnetgigs` puis `helm rollback dotnetgigs <révision>`.
C'est un argument central en faveur de Helm par rapport à des `kubectl apply` successifs.

**8.7 ⚠ Pourquoi vos Services ne sont-ils pas préfixés par le nom de la release, contre
la convention Helm ?**
Parce que les applications résolvent leurs dépendances par nom DNS fixe
(`jobs-api`, `sql-data`). Préfixer imposerait de réécrire la configuration de chaque
app à chaque release. La contrepartie, assumée et documentée : **une seule release par
namespace** — ce qui est de toute façon la bonne façon d'isoler des environnements, un
namespace par environnement.

**8.8 À quoi servent vraiment vos étiquettes ?**
Elles sont fonctionnelles, pas décoratives : les Services sélectionnent les pods par
étiquette, les NetworkPolicy désignent les flux par
`app.kubernetes.io/component`, les règles d'affinité utilisent les mêmes sélecteurs, et
les requêtes Kibana filtrent par `kubernetes.labels.app_kubernetes_io/component` et
`dotnetgigs.io/tier`. Démonstration :
```powershell
kubectl -n dotnetgigs get pods -L app.kubernetes.io/component,dotnetgigs.io/tier
```

---

## 9 — Questions pièges

**9.1 Pourquoi ne pas avoir simplement utilisé `kubectl expose` et des NodePort ?**
Un NodePort ouvre un port sur **tous** les nœuds, sans TLS ni routage par nom d'hôte, et
contredit l'exigence « seules les apps à appeler de l'extérieur sont ouvertes ».
L'Ingress centralise un point d'entrée unique, termine le TLS et laisse tout le reste en
ClusterIP.

**9.2 Et si je supprime un pod `web` pendant la démonstration ?**
Le Deployment en recrée un immédiatement ; comme il y a deux réplicas répartis sur des
nœuds différents par anti-affinité, le site reste disponible pendant ce temps. On peut
le faire en direct : `kubectl -n dotnetgigs delete pod -l app.kubernetes.io/component=web`
en rechargeant la page.

**9.3 Si la sonde de vivacité était en HTTP sur `web`, qu'est-ce qui changerait ?**
Si `jobs-api` ralentissait, la page d'accueil de `web` deviendrait lente, la sonde de
vivacité échouerait et Kubernetes **tuerait** des pods `web` parfaitement sains —
amplifiant la panne. D'où le choix : vivacité en TCP (le processus est-il vivant ?),
préparation en HTTP (peut-il servir ?).

**9.4 Un pod reste en `Pending`. Qu'est-ce que vous regardez ?**
`kubectl describe pod` → événements du scheduler. Les causes habituelles : pas assez de
CPU/mémoire demandable sur les nœuds, PVC non lié (pas de StorageClass), ou contrainte
d'affinité/anti-affinité insatisfiable. C'est précisément ce dernier cas que nos
affinités « préférées » évitent.

**9.5 Un pod est en `CrashLoopBackOff`. Votre méthode ?**
`kubectl logs <pod> --previous` pour la sortie de l'instance morte, puis
`kubectl describe pod` pour le motif de sortie (OOMKilled ? échec de sonde ?). C'est
exactement comme nous avons diagnostiqué Redis et RabbitMQ : `Operation not permitted`
au chown, causé par `drop: ALL`.

**9.6 ⚠ `kubectl get hpa` affiche `<unknown>` dans TARGETS. Pourquoi ?**
metrics-server n'est pas opérationnel. Sur kind, il lui faut `--kubelet-insecure-tls`,
les kubelets ayant des certificats auto-signés par nœud. Contrôle :
`kubectl top nodes` doit répondre. Le patch est versionné dans
[infra/bootstrap/metrics-server-kind-patch.yaml](../infra/bootstrap/metrics-server-kind-patch.yaml).

**9.7 Votre application ne redémarre-t-elle pas en boucle au premier déploiement, le
temps que SQL Server soit prêt ?**
Si, et c'est voulu : les sondes de **démarrage** de `jobs-api` et `applicants-api`
interrogent réellement la base, avec une marge généreuse. Tant que le seed n'est pas
fini, les pods ne sont pas prêts, donc ne reçoivent pas de trafic. C'est la bonne
réponse à un ordre de démarrage non garanti — Kubernetes n'a pas de `depends_on`.

**9.8 Pourquoi ne pas avoir mis d'`initContainer` d'attente de la base ?**
C'était une option. La sonde de démarrage obtient le même résultat sans conteneur
supplémentaire, et surtout elle continue de protéger **après** le démarrage : si la base
devient indisponible plus tard, la sonde de préparation retire le pod du Service, ce
qu'un initContainer ne fait pas.

**9.9 ⚠ Avec deux réplicas de `web` et des sessions en mémoire, qu'arrive-t-il à un
utilisateur connecté ?**
Bonne question de fond : les sessions d'`identity-api` sont stockées dans **Redis**
(`user-data`), donc partagées, et `web` n'a pas d'état propre à conserver entre deux
requêtes. C'est ce qui rend les réplicas de `web` sûrs. Si `web` stockait un état en
mémoire, il faudrait soit l'externaliser, soit des sessions collantes au niveau de
l'ingress — la première solution étant la bonne.

**9.10 Votre `docker-compose.yml` sert-il encore à quelque chose ?**
Il reste la référence des liaisons entre services, et il permet de vérifier une image
sans cluster. Nous l'avons corrigé par des healthchecks pour qu'il reproduise le
comportement obtenu sous Kubernetes — notamment sur le crash de démarrage
d'`identity-api`.

---

## 10 — Demandes de démonstration en direct

À préparer et chronométrer. Chaque élément doit tenir en moins d'une minute.

| Le jury demande | Vous faites |
|---|---|
| « Montrez l'application » | onglet déjà ouvert sur `https://dotnetgigs.localhost:8443` |
| « Montrez que le HTTP est refusé » | `curl.exe -k -I --resolve dotnetgigs.localhost:8000:127.0.0.1 http://dotnetgigs.localhost:8000/` → 308 |
| « Montrez tous vos objets » | `kubectl -n dotnetgigs get all,ingress,networkpolicy,pdb,secret,sa` |
| « Montrez le placement des pods » | `kubectl -n dotnetgigs get pods -o wide --sort-by=.spec.nodeName` |
| « Montrez la consommation réelle » | `kubectl -n dotnetgigs top pods` |
| « Faites tomber un pod » | `kubectl -n dotnetgigs delete pod -l app.kubernetes.io/component=web` puis `get pods -w` |
| « Prouvez le cloisonnement » | les deux `exec ... /dev/tcp/sql-data/1433` (un qui expire, un qui passe) |
| « Prouvez le RBAC » | les trois `kubectl auth can-i --as=system:serviceaccount:...` |
| « Faites scaler » | `load-test.ps1 -Workers 3 -Duration 420s` + `get hpa -w` |
| « Montrez Prometheus » | onglet `localhost:9090` → Targets, puis une requête PromQL du plan de contrôle |
| « Montrez vos tableaux de bord » | onglet Grafana `localhost:3000` → « DotNetGigs - État de la plateforme » |
| « Montrez les logs d'un service » | onglet Kibana → tableau de bord, puis filtre KQL sur un service |
| « Trouvez une erreur » | recherche sauvegardée « Erreurs applicatives » |

> Conseil : lancer le test de charge **au début** de la partie scalabilité et continuer à
> parler pendant la montée — le premier scale-up prend ~40 s, les 20 minutes sont
> courtes.

---

## 11 — Questions individuelles

Le jury vérifie que chacun a fait du technique (50 % minimum exigé) et comprend
l'ensemble. Chaque membre doit pouvoir répondre à ces trois questions sur **son** lot,
et aux questions générales sur les autres.

**11.1 Qu'avez-vous fait personnellement, techniquement ?**
Répondre par des fichiers précis et des décisions, pas par des catégories. Exemples :
« j'ai écrit `generate-tls-cert.ps1` et configuré l'Ingress TLS ; j'ai dû ajouter un SAN
au certificat parce que `curl` le rejetait sans » est une réponse ; « je me suis occupé
de la sécurité » n'en est pas une.

**11.2 Quelle difficulté avez-vous rencontrée sur votre partie, et comment l'avez-vous
résolue ?**
Chaque lot en a une bien documentée :
- images / base de données → le `sleep 25` du script de seed et la non-idempotence des
  `CREATE DATABASE` au redémarrage ;
- chart / ressources → les affinités obligatoires qui laissaient les pods en `Pending`
  sur trois nœuds ;
- cluster / sécurité → kindnet qui accepte les NetworkPolicy sans les appliquer, et les
  deux pièges silencieux du test de charge (308 et `-H "Host:"` ignoré en Go) ;
- observabilité → les codes ANSI d'ASP.NET Core qui empêchaient d'extraire le niveau de
  log, et Elasticsearch qui plantait sur les cgroups v2.

**11.3 Expliquez-moi la partie d'un autre membre.**
C'est la question qui fait la différence. Réviser le
[questionnaire de compréhension](questionnaire-comprehension.md) en entier, pas
seulement ses propres sections.

---

## 12 — Questions de recul

**12.1 Qu'apporte Kubernetes par rapport au docker-compose fourni ?**
Trois apports vérifiés sur ce projet précis : auto-réparation (le crash de démarrage
d'`identity-api` se résout seul, alors qu'en compose il restait mort faute de
`restart: always`), scalabilité pilotée par métrique (HPA, inexistant en compose), et
cloisonnement avec exposition minimale (un seul service public en HTTPS, flux internes
autorisés un par un, là où un réseau compose est plat). S'y ajoutent la planification
par ressources, les sondes et un déploiement reproductible par chart sur n'importe quel
cluster.

**12.2 Quelles sont les limites de votre travail ?**
À dire franchement, c'est mieux reçu que de les laisser découvrir : certificat
auto-signé ; Secrets en base64 dans etcd sans coffre externe ; pas de restriction
d'egress ; SQL Server, Redis et RabbitMQ en instance unique (pas de HA des données) ;
Elasticsearch en `single-node` sans authentification ; pas de chaîne CI/CD — le
déploiement est scripté mais déclenché à la main ; sondes de vivacité volontairement
simples.

**12.3 Que feriez-vous d'abord si ce projet partait en production ?**
Dans cet ordre : cert-manager avec un certificat reconnu ; un coffre à secrets (Azure
Key Vault + CSI driver) ; une base managée (Azure SQL) au lieu d'un pod ; une CI/CD
(build, push, `helm upgrade` sur tag) ; Alertmanager pour passer de la collecte de
métriques à la **détection** ; puis une politique d'egress construite progressivement.

**12.4 Combien coûterait ce cluster sur Azure ?**
Trois nœuds `Standard_D2s_v3` (2 vCPU, 8 Go) à environ 70–90 € par mois et par nœud en
France Centre, soit ~250 €/mois hors stockage, IP publique et sortie réseau. Le plan de
contrôle AKS est gratuit (offre Free). La bonne optimisation serait de sortir SQL Server
et Elasticsearch du cluster vers des services managés, ce qui permettrait des nœuds plus
petits.

**12.5 Si vous recommenciez, que feriez-vous différemment ?**
Commencer par la lecture du code plutôt que du seul `docker-compose` (la cartographie
réelle des flux conditionne les NetworkPolicy, l'affinité et l'Ingress), vérifier dès le
départ que le CNI applique les NetworkPolicy, et mesurer la consommation au repos avant
de fixer les demandes CPU — les deux surprises du projet venaient de là.

---

### Rappels de rendu

- Dépôt Git sur **un seul compte** du groupe, adresse envoyée à vincent.leclerc@ynov.com
  avant le **11 janvier 2027, 23h59**, objet contenant la section et le nom du projet.
- `AUTHORS.TXT` : nom de groupe, section et responsabilités effectives **à compléter**.
- Vérifier avant envoi que le dépôt contient bien : Dockerfile, templates Helm, chart
  complet, configurations Prometheus et EFK, README et schéma d'architecture.
- Absence à la soutenance = 0 pour le membre concerné.
