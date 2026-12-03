{{/*
Labels on every object (Kubernetes recommended labels).
*/}}
{{- define "historical-qa-retrieval.labels" -}}
{{ include "historical-qa-retrieval.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{/*
Labels used in selectors. A Deployment selector cannot change after creation,
so keep these stable.
*/}}
{{- define "historical-qa-retrieval.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}
