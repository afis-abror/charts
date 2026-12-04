{{/*
Expand the name of the chart.
*/}}
{{- define "chipervault.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Fullname: chart name or override.
*/}}
{{- define "chipervault.fullname" -}}
{{- default (include "chipervault.name" .) .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Chart name and version as a label.
*/}}
{{- define "chipervault.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Service account name.
*/}}
{{- define "chipervault.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "chipervault.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Common labels.
*/}}
{{- define "chipervault.labels" -}}
helm.sh/chart: {{ include "chipervault.chart" . }}
{{ include "chipervault.selectorLabels" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels.
*/}}
{{- define "chipervault.selectorLabels" -}}
app.kubernetes.io/name: {{ include "chipervault.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Headless service FQDN used for raft join_seeds.
*/}}
{{- define "chipervault.headlessFqdn" -}}
{{ include "chipervault.fullname" . }}-headless.{{ .Release.Namespace }}.svc.cluster.local
{{- end }}

{{/*
Root password env reference: existing secret or chart-managed one.
*/}}
{{- define "chipervault.rootPasswordEnv" -}}
{{- if .Values.rootPasswordExistingSecret }}
name: {{ .Values.rootPasswordExistingSecret }}
key: {{ .Values.rootPasswordSecretKey }}
{{- else }}
name: {{ include "chipervault.fullname" . }}-rootpass
key: {{ .Values.rootPasswordSecretKey }}
{{- end }}
{{- end }}
