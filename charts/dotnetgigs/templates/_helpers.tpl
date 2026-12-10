{{/*
=============================================================================
  Helpers du chart dotnetgigs
=============================================================================

Choix de nommage important
--------------------------
Les noms des Services sont les noms "nus" des composants (web, jobs-api,
sql-data...) et ne sont PAS prefixes par le nom de la release. Raison : les
applications .NET resolvent leurs dependances par nom DNS, et ces noms sont
injectes en variables d'environnement. Garder des noms stables rend la
configuration lisible et le DNS previsible (http://jobs-api).

Consequence assumee : une seule release du chart par namespace. Pour en
deployer plusieurs sur le meme cluster, on utilise des namespaces distincts
(ex. dotnetgigs-dev / dotnetgigs-prod), ce qui est de toute facon la bonne
pratique.

A noter : les noms de Services Kubernetes doivent respecter la RFC 1035 et ne
peuvent donc PAS contenir de point. Les noms de l'enonce (jobs.api,
identity.api, sql.data...) sont convertis en jobs-api, identity-api, sql-data.
*/}}

{{/* ------------------------------------------------------------------ noms */}}

{{- define "dotnetgigs.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "dotnetgigs.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/* ---------------------------------------------------------------- labels */}}

{{/*
Etiquettes communes posees sur TOUTES les ressources du chart.
L'enonce demande explicitement d'utiliser les etiquettes pour organiser les
elements : on suit les conventions officielles app.kubernetes.io/* afin que
kubectl, Prometheus et Kibana puissent filtrer de maniere homogene.

Usage : {{- include "dotnetgigs.labels" (dict "ctx" . "component" "web" "tier" "frontend") | nindent 4 }}
*/}}
{{- define "dotnetgigs.labels" -}}
helm.sh/chart: {{ include "dotnetgigs.chart" .ctx }}
app.kubernetes.io/managed-by: {{ .ctx.Release.Service }}
app.kubernetes.io/part-of: dotnetgigs
app.kubernetes.io/version: {{ .ctx.Chart.AppVersion | quote }}
{{ include "dotnetgigs.selectorLabels" . }}
{{- if .tier }}
dotnetgigs.io/tier: {{ .tier }}
{{- end }}
{{- with .ctx.Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end -}}

{{/*
Etiquettes de SELECTION : strictement le sous-ensemble immuable.
Un selecteur de Deployment/StatefulSet est immuable apres creation : on n'y met
donc jamais de valeur susceptible de changer (version, tier...), sinon toute
mise a jour du chart echouerait.
*/}}
{{- define "dotnetgigs.selectorLabels" -}}
app.kubernetes.io/name: {{ include "dotnetgigs.name" .ctx }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* ----------------------------------------------------------------- image */}}

{{/*
Construit la reference complete d'une image a partir du registre global et de
la definition du composant. Permet de basculer de Docker Hub vers ACR en ne
changeant qu'une seule valeur (global.imageRegistry).

Les images publiques (redis, rabbitmq) portent "publicImage: true" dans les
values et ne sont jamais prefixees par le registre prive : elles sont tirees
directement depuis Docker Hub public.

Usage : {{ include "dotnetgigs.image" (dict "ctx" . "image" $c.image "public" $c.publicImage) }}
*/}}
{{- define "dotnetgigs.image" -}}
{{- $registry := "" -}}
{{- if not .public -}}
{{- $registry = .ctx.Values.global.imageRegistry | default "" -}}
{{- end -}}
{{- $repo := .image.repository | required "image.repository est obligatoire" -}}
{{- $tag := .image.tag | default .ctx.Chart.AppVersion -}}
{{- if $registry -}}
{{- printf "%s/%s:%s" (trimSuffix "/" $registry) $repo $tag -}}
{{- else -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end -}}
{{- end -}}

{{/* -------------------------------------------------------------- affinite */}}

{{/*
Construit le bloc d'affinite d'un composant :

  1. nodeAffinity  : preference pour les noeuds portant l'etiquette
                     role=<nodeRole> (apps pour les microservices,
                     data pour les composants avec etat).

  2. podAffinity   : preference pour etre co-localise sur le MEME noeud que les
                     composants listes dans "colocateWith". C'est la "regle
                     d'affinite" demandee par l'enonce : rapprocher les pods qui
                     echangent beaucoup reduit la latence reseau (trafic
                     intra-noeud, sans traversee du reseau overlay).

  3. podAntiAffinity : les replicas d'un meme composant sont repartis sur des
                     noeuds differents (haute disponibilite : la perte d'un
                     noeud ne supprime pas tous les replicas).

Toutes les regles sont "preferred" et non "required" : sur un cluster a 2 ou 3
noeuds, des regles obligatoires qui se contredisent (web veut etre avec
jobs-api, jobs-api veut etre avec sql-data, sql-data est sur le noeud data)
rendraient les pods ineligibles au scheduling et les laisseraient en Pending.
Les poids permettent de hierarchiser les preferences sans jamais bloquer.

Usage : {{- include "dotnetgigs.affinity" (dict "ctx" . "component" $c "name" $name) | nindent 6 }}
*/}}
{{- define "dotnetgigs.affinity" -}}
{{- $ctx := .ctx -}}
{{- $c := .component -}}
{{- if $c.affinity -}}
{{/* Un bloc d'affinite explicite dans les values prend le pas sur la generation automatique. */}}
{{ toYaml $c.affinity }}
{{- else -}}
{{- if $c.nodeRole }}
nodeAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
    - weight: {{ $ctx.Values.affinityWeights.nodeRole | default 30 }}
      preference:
        matchExpressions:
          - key: role
            operator: In
            values:
              - {{ $c.nodeRole | quote }}
{{- end }}
{{- if $c.colocateWith }}
podAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
    {{- range $c.colocateWith }}
    - weight: {{ $ctx.Values.affinityWeights.colocate | default 80 }}
      podAffinityTerm:
        topologyKey: kubernetes.io/hostname
        labelSelector:
          matchLabels:
            app.kubernetes.io/name: {{ include "dotnetgigs.name" $ctx }}
            app.kubernetes.io/instance: {{ $ctx.Release.Name }}
            app.kubernetes.io/component: {{ . | quote }}
    {{- end }}
{{- end }}
{{- if $c.spreadReplicas }}
podAntiAffinity:
  preferredDuringSchedulingIgnoredDuringExecution:
    - weight: {{ $ctx.Values.affinityWeights.spread | default 50 }}
      podAffinityTerm:
        topologyKey: kubernetes.io/hostname
        labelSelector:
          matchLabels:
            {{- include "dotnetgigs.selectorLabels" (dict "ctx" $ctx "component" .name) | nindent 12 }}
{{- end }}
{{- end -}}
{{- end -}}

{{/* ------------------------------------------------------- securityContext */}}

{{/*
Contexte de securite applique aux microservices .NET.
Les images ASP.NET Core 2.1 ecoutent sur le port 80, ce qui exige
normalement les privileges root. On les fait donc tourner en root mais avec
l'escalade de privileges et les capabilities retirees, et un systeme de
fichiers racine en lecture seule quand c'est possible.
*/}}
{{- define "dotnetgigs.containerSecurityContext" -}}
allowPrivilegeEscalation: false
capabilities:
  drop:
    - ALL
{{- end -}}
