{{- /* ORDS database connection credentials rendered by OpenBao Agent */ -}}
{{- with secret "secret/data/services/apex/{{ env "SERVICE_ID" }}" -}}
db.password={{ .Data.data.ords_public_user_password }}
apex.public.user.password={{ .Data.data.apex_public_user_password }}
apex.listener.password={{ .Data.data.apex_listener_password }}
apex.rest.public.user.password={{ .Data.data.apex_rest_public_user_password }}
{{- end }}
