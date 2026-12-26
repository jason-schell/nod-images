# Docker-Proxy für Nod: dasselbe Node-Image wie in n8n's compose.yaml (BASE inkl. Digest)
# plus docker-proxy.mjs, damit Portainer CE keinen relativen Bind-Mount braucht.
ARG BASE
FROM ${BASE}
COPY docker-proxy.mjs /app/docker-proxy.mjs
