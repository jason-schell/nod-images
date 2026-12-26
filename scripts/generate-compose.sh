#!/usr/bin/env bash
# Erzeugt aus n8n's offizieller deployment/self-host/compose.yaml eine Variante für
# Portainer CE: fertige Images aus GHCR statt lokalem Build, keine relativen Pfade,
# Instanzname über NOD_INSTANCE. Bricht ab, wenn sich die Upstream-Struktur ändert,
# damit Änderungen von n8n bewusst geprüft werden statt still kaputtzugehen.
#
# Nutzung: generate-compose.sh <upstream self-host dir> <registry> <tag> <upstream sha>
# Ausgabe: fertige compose.yaml auf stdout.
# Optional: YQ="docker run --rm -i -e REGISTRY -e TAG -e SHA mikefarah/yq:4" für lokale Tests.
set -euo pipefail

src=$1
export REGISTRY=$2 TAG=$3 SHA=$4
read -ra yq <<< "${YQ:-yq}"
fail() { echo "::error::$*" >&2; exit 1; }
sorted() { LC_ALL=C sort | tr '\n' ' '; }

# 1. Upstream-Struktur prüfen
services=$("${yq[@]}" '.services | keys | .[]' < "$src/compose.yaml" | sorted)
expected=$(printf '%s\n' browser https postgres runtime server workspace workspace-network | sorted)
[ "$services" = "$expected" ] || fail "Upstream-Services haben sich geändert: $services"

envkeys=$(sed -nE 's/^([A-Z_][A-Z0-9_]*)=.*/\1/p' "$src/.env.example" | sorted)
expected=$(printf '%s\n' COMPOSE_PROJECT_NAME PORT NOD_BIND_ADDRESS NOD_PUBLIC_URL NOD_AUTH_TOKEN \
  NOD_VAULT_KEY NOD_POSTGRES_PASSWORD NOD_ANALYTICS_ENABLED NOD_SERVER_MEMORY \
  NOD_BROWSER_MEMORY NOD_WORKSPACE_MEMORY | sorted)
[ "$envkeys" = "$expected" ] || fail "Upstream .env.example hat neue/andere Variablen: $envkeys"

# 2. Umbauen
out=$("${yq[@]}" '
  del(.name) |
  del(.services.https) |
  del(.volumes["https-data"]) | del(.volumes["https-config"]) |
  del(.services[].build) |
  del(.services.server.env_file) |
  del(.services["workspace-network"].pull_policy) |
  .services.server.environment.NOD_ANALYTICS_ENABLED = "${NOD_ANALYTICS_ENABLED:-false}" |
  .services.server.image = strenv(REGISTRY) + "/nod-server:" + strenv(TAG) |
  .services.browser.image = strenv(REGISTRY) + "/nod-browser:" + strenv(TAG) |
  .services.workspace.image = strenv(REGISTRY) + "/nod-workspace:" + strenv(TAG) |
  .services["workspace-network"].image = strenv(REGISTRY) + "/nod-workspace:" + strenv(TAG) |
  .services.runtime.image = strenv(REGISTRY) + "/nod-runtime:" + strenv(TAG) |
  .services.runtime.volumes |= map(select(. != "./docker-proxy.mjs:/app/docker-proxy.mjs:ro")) |
  . head_comment = "Generiert aus n8n-io/nod@" + strenv(SHA) + " - nicht von Hand bearbeiten. Variablen: siehe README.md"
' < "$src/compose.yaml" | sed 's/\${COMPOSE_PROJECT_NAME:-nod-server}/${NOD_INSTANCE:?missing}/g')

# 3. Ergebnis prüfen
grep -qE 'COMPOSE_PROJECT_NAME|NOD_IMAGE_TAG|NOD_ENV_FILE' <<< "$out" && fail "Unersetzte Upstream-Variablen übrig"
[ "$("${yq[@]}" '[.services[] | select(has("build"))] | length' <<< "$out")" = 0 ] || fail "build-Abschnitte übrig"
[ "$("${yq[@]}" '[.. | select(tag == "!!str") | select(test("^[.][.]?/"))] | length' <<< "$out")" = 0 ] \
  || fail "Relative Pfade übrig (Portainer CE kann die nicht)"
bad=$("${yq[@]}" '.services[].image' <<< "$out" \
  | grep -vE "^${REGISTRY}/nod-(server|browser|workspace|runtime):${TAG}\$|@sha256:[0-9a-f]{64}\$" || true)
[ -z "$bad" ] || fail "Unerwartete Images: $bad"
if docker compose version >/dev/null 2>&1; then
  NOD_INSTANCE=test NOD_AUTH_TOKEN=x NOD_VAULT_KEY=x NOD_POSTGRES_PASSWORD=x \
    docker compose --project-name validate -f - config -q <<< "$out" || fail "docker compose config fehlgeschlagen"
fi

printf '%s\n' "$out"
