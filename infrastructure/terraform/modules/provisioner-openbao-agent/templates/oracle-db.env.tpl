{{- /* Oracle Database credentials rendered by OpenBao Agent */ -}}
{{- with secret "database/creds/{{ env "SERVICE_ID" }}-app" -}}
ORACLE_APP_USER={{ .Data.username }}
ORACLE_APP_PASSWORD={{ .Data.password }}
{{- end }}
{{- with secret "secret/data/services/apex/{{ env "SERVICE_ID" }}" -}}
ORACLE_SYS_PASSWORD={{ .Data.data.oracle_sys_password }}
{{- end }}
