{{/* Ollama runs as root by default; this satisfies the restricted Pod Security level. */}}
{{- define "llm.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
fsGroup: 1000
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "llm.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}

{{/* The models volume doubles as HOME, because the root filesystem is read-only. */}}
{{- define "llm.storageEnv" -}}
- name: HOME
  value: /data
- name: OLLAMA_MODELS
  value: /data/models
{{- end }}

{{- define "llm.volumes" -}}
- name: data
  persistentVolumeClaim:
    claimName: ollama-models
- name: tmp
  emptyDir: {}
{{- end }}

{{- define "llm.volumeMounts" -}}
- name: data
  mountPath: /data
- name: tmp
  mountPath: /tmp
{{- end }}
