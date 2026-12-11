{{/* vim: set filetype=mustache: */}}
{{/*
Expand the name of the chart.
Will produce "app" with current settings.
*/}}
{{- define "app.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
Will produce "app-stag" with current settings.
*/}}
{{- define "app.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Create chart name and version as used by the chart label.
Will produce "app-0.6.1" with current settings.
*/}}
{{- define "app.chart" -}}
  {{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Shorthand for component names
*/}}
{{- define "app.web-env.name" -}}
{{- include "app.fullname" . -}}-web-env
{{- end -}}
{{- define "app.web-env-migrations.name" -}}
{{- include "app.fullname" . -}}-web-env-migrations
{{- end -}}
{{- define "app.web.name" -}}
{{- include "app.fullname" . -}}-web
{{- end -}}
{{- define "app.web-tls.name" -}}
{{- include "app.fullname" . -}}-web-tls
{{- end -}}
{{- define "app.web.port" -}}
{{- .Values.web.service.port -}}
{{- end -}}

{{/*
Common labels
*/}}
{{- define "app.labels" -}}
helm.sh/chart: {{ include "app.chart" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/name: {{ include "app.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/*
Selector labels
*/}}
{{- define "app.web.selectorLabels" -}}
app.kubernetes.io/name: {{ include "app.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: web
{{- end -}}

{{/* Validate combinations whose safety depends on multiple values. */}}
{{- define "nextjs.validate" -}}
{{- $web := .Values.web -}}
{{- if and (not $web.service.enabled) (or $web.ingress.enabled $web.httpRoute.enabled) -}}
{{- fail "nextjs: chart-managed routing requires web.service.enabled" -}}
{{- end -}}
{{- if and $web.hpa.enabled (or (lt (int $web.replicaCount) 1) (not (or $web.hpa.cpu $web.hpa.memory $web.hpa.requests))) -}}
{{- fail "nextjs: HPA requires web.replicaCount >= 1 and at least one of cpu, memory or requests" -}}
{{- end -}}
{{- range $probe := list $web.startupProbe $web.livenessProbe -}}
{{- if and $probe.enabled (ne (int $probe.successThreshold) 1) -}}
{{- fail "nextjs: startup and liveness probes require successThreshold=1" -}}
{{- end -}}
{{- end -}}
{{- if and $web.hpa.enabled (lt (int $web.hpa.maxReplicas) (int $web.replicaCount)) -}}
{{- fail "nextjs: web.hpa.maxReplicas must be at least web.replicaCount" -}}
{{- end -}}
{{- $pdb := $web.podDisruptionBudget -}}
{{- if and $pdb.enabled (eq (ne $pdb.minAvailable nil) (ne $pdb.maxUnavailable nil)) -}}
{{- fail "nextjs: set exactly one of minAvailable or maxUnavailable for an enabled podDisruptionBudget" -}}
{{- end -}}
{{- range $key := list "cachePersistentVolume" "dataVolume" -}}
{{- $vol := index $web $key -}}
{{- if $vol.enabled -}}
{{- if and $vol.existingClaim $vol.volumeName -}}
{{- fail (printf "nextjs: web.%s.existingClaim and volumeName are mutually exclusive" $key) -}}
{{- end -}}
{{- if and (not $vol.existingClaim) (or (gt (int $web.replicaCount) 1) (and $web.hpa.enabled (gt (int $web.hpa.maxReplicas) 1))) (not (has "ReadWriteMany" $vol.accessModes)) -}}
{{- fail (printf "nextjs: web.%s needs ReadWriteMany for a chart-managed writable PVC with multiple replicas; this does not coordinate Next.js caches" $key) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
