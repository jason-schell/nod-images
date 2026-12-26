#!/usr/bin/env bash
# Erzeugt die Portainer-Variablen (inkl. neuer Geheimnisse) für eine Nod-Instanz.
# Die Datei landet außerhalb des Repos und wird in Portainer per
# "Load variables from .env file" geladen. Gut aufbewahren (Passwortmanager):
# ohne NOD_VAULT_KEY sind gespeicherte Zugangsdaten nicht mehr lesbar.
#
# Nutzung: new-instance.sh <name> <port> <https-url> [zieldatei]
# Beispiel: new-instance.sh jason 4310 https://nod.jasonschell.dev
set -euo pipefail

name=${1:?Name fehlt} port=${2:?Port fehlt} url=${3:?URL fehlt}
file=${4:-$HOME/nod-secrets/nod-$name.env}

[[ $name =~ ^[a-z0-9][a-z0-9_-]*$ ]] || { echo "Name: nur a-z, 0-9, - und _" >&2; exit 1; }
[[ $port =~ ^[0-9]+$ ]] || { echo "Port muss eine Zahl sein" >&2; exit 1; }
[[ $url =~ ^https://[a-z0-9.-]+$ ]] || { echo "URL muss https://host sein (ohne Pfad)" >&2; exit 1; }
if [ -e "$file" ]; then echo "$file existiert schon - nicht überschrieben." >&2; exit 1; fi

umask 077
mkdir -p "$(dirname "$file")"
cat > "$file" <<EOF
NOD_INSTANCE=$name
PORT=$port
NOD_PUBLIC_URL=$url
NOD_AUTH_TOKEN=$(openssl rand -hex 32)
NOD_VAULT_KEY=$(openssl rand -base64 32)
NOD_POSTGRES_PASSWORD=$(openssl rand -hex 32)
NOD_ANALYTICS_ENABLED=false
NOD_SERVER_MEMORY=1536m
NOD_BROWSER_MEMORY=1536m
NOD_WORKSPACE_MEMORY=1g
EOF
echo "Gespeichert: $file"
