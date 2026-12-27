#!/bin/bash
# Nächtliches Backup aller Nod-Instanzen (Portainer-Stacks "nod-*") mit Nods offiziellem
# backup.sh (n8n-io/nod, deployment/self-host). Läuft per Cron:
#   /boot/config/plugins/dynamix/nod-backup.cron  (täglich 03:30)
#
# Pro Instanz entsteht <ZIEL>/<stack>/<datum>/ mit:
#   .env (inkl. Geheimnisse!), source-commit, postgres.dump, *.tar.gz, complete
#   + compose.yaml und restore.sh in passender Version (für die Wiederherstellung)
# Die Nod-Instanz ist währenddessen für einige Sekunden gestoppt (server, browser, workspace).
#
# Manuell starten:   bash /mnt/user/appdata/nod-backup/nod-backup.sh
# Log:               /mnt/user/Cache-Backup/nod/backup.log
#
# WIEDERHERSTELLEN (Beispiel nod-jason, Backup-Ordner B):
#   1. Portainer: Stack nod-jason stoppen und löschen.
#   2. Alte Volumes löschen (nur wenn wirklich wiederhergestellt werden soll!):
#        docker volume ls -q --filter label=com.docker.compose.project=nod-jason | xargs -r docker volume rm
#   3. R=$(mktemp -d); cp B/compose.yaml B/restore.sh "$R"/; cp B/source-commit "$R"/source-revision
#      sh "$R"/restore.sh B nod-jason      # legt Volumes an, spielt Datenbank + Dateien zurück
#   4. Portainer: Stack nod-jason wie gewohnt neu anlegen (Repo, portainer/compose.yaml,
#      Variablen aus B/.env bzw. ~/nod-secrets/nod-jason.env). Die Volumes werden übernommen.
#   Hinweis: compose.yaml/restore.sh müssen zum source-commit des Backups passen – deshalb
#   liegen sie im Backup-Ordner. Neuere Nod-Version danach einfach per Git-Update ausrollen.

set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077

DEST=${NOD_BACKUP_DEST:-/mnt/user/Cache-Backup/nod}
KEEP=${NOD_BACKUP_KEEP:-7}
BASE=/mnt/user/appdata/nod-backup
LOG=$DEST/backup.log

mkdir -p "$DEST" "$BASE/upstream" || exit 1
if [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 1048576 ]; then
  tail -n 2000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
fi
exec > >(tee -a "$LOG") 2>&1

log() { echo "[$(date '+%F %T')] $*"; }
notify() {
  /usr/local/emhttp/webGui/scripts/notify -e "Nod Backup" -s "$1" -d "$2" -i "$3" >/dev/null 2>&1 || true
}

exec 9>/tmp/nod-backup.lock
flock -n 9 || { log "Läuft bereits – abgebrochen."; exit 1; }

portainer_data=$(docker inspect Portainer-CE \
  --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' 2>/dev/null)
[ -n "$portainer_data" ] || { log "FEHLER: Portainer-Datenordner nicht gefunden."; notify "Nod Backup fehlgeschlagen" "Portainer-Datenordner nicht gefunden" alert; exit 1; }

projects=$(docker ps -a --filter label=com.docker.compose.service=server \
  --format '{{.Label "com.docker.compose.project"}}' | grep -E '^nod-[a-z0-9_-]+$' | sort -u)
[ -n "$projects" ] || { log "FEHLER: Keine Nod-Stacks gefunden."; notify "Nod Backup fehlgeschlagen" "Keine Nod-Stacks gefunden" alert; exit 1; }

failed=()
log "Start – Stacks: $(echo $projects)"

backup_project() {
  local project=$1 wd stackdir rev up stage target rc
  wd=$(docker ps -a --filter "label=com.docker.compose.project=$project" --filter label=com.docker.compose.service=server \
    --format '{{.Label "com.docker.compose.project.working_dir"}}' | head -1)
  case "$wd" in /data/*) ;; *) log "$project: unerwarteter Arbeitsordner '$wd'"; return 1 ;; esac
  wd=$portainer_data${wd#/data}
  stackdir=$(dirname "$wd")
  for f in "$wd/compose.yaml" "$stackdir/stack.env" "$stackdir/UPSTREAM_COMMIT"; do
    [ -f "$f" ] || { log "$project: $f fehlt"; return 1; }
  done
  rev=$(tr -d '[:space:]' < "$stackdir/UPSTREAM_COMMIT")
  [[ $rev =~ ^[0-9a-f]{40}$ ]] || { log "$project: ungültiger UPSTREAM_COMMIT"; return 1; }

  # Offizielle Skripte in passender Version (einmal pro Nod-Version herunterladen)
  up=$BASE/upstream/$rev
  if [ ! -s "$up/backup.sh" ] || [ ! -s "$up/restore.sh" ]; then
    mkdir -p "$up.tmp"
    for s in backup.sh restore.sh; do
      curl -fsSL --retry 3 "https://raw.githubusercontent.com/n8n-io/nod/$rev/deployment/self-host/$s" -o "$up.tmp/$s" \
        || { log "$project: Download von $s fehlgeschlagen"; rm -rf "$up.tmp"; return 1; }
    done
    rm -rf "$up" && mv "$up.tmp" "$up"
  fi

  stage=$(mktemp -d /tmp/nod-backup.XXXXXX)
  cp "$wd/compose.yaml" "$stage/compose.yaml"
  { cat "$stackdir/stack.env"; printf '\nCOMPOSE_PROJECT_NAME=%s\n' "$project"; } > "$stage/.env"
  echo "$rev" > "$stage/source-revision"
  cp "$up/backup.sh" "$stage/backup.sh"

  mkdir -p "$DEST/$project"
  target=$DEST/$project/$(date +%Y-%m-%d_%H%M%S)
  log "$project: Backup nach $target (Nod ${rev:0:12})"
  if env -u NOD_ENV_FILE -u DATABASE_URL -u NOD_AUTH_TOKEN -u NOD_VAULT_KEY -u NOD_POSTGRES_PASSWORD \
      sh "$stage/backup.sh" "$target"; then
    cp "$stage/compose.yaml" "$up/restore.sh" "$target/"
    log "$project: OK ($(du -sh "$target" | cut -f1))"
    rc=0
  else
    log "$project: FEHLGESCHLAGEN"
    rc=1
  fi
  rm -rf "$stage"

  # Rotation: unvollständige Läufe (außer dem gerade fehlgeschlagenen) und alte Backups entfernen
  local d n=0
  for d in $(ls -1d "$DEST/$project"/*/ 2>/dev/null | sort -r); do
    d=${d%/}
    if [ -f "$d/complete" ]; then
      n=$((n + 1))
      [ "$n" -gt "$KEEP" ] && { rm -rf "$d"; log "$project: altes Backup entfernt: $(basename "$d")"; }
    elif [ "$d" != "$target" ]; then
      rm -rf "$d"; log "$project: unvollständiges Backup entfernt: $(basename "$d")"
    fi
  done
  return $rc
}

for p in $projects; do
  backup_project "$p" || failed+=("$p")
done

if [ ${#failed[@]} -gt 0 ]; then
  log "Ende – FEHLER bei: ${failed[*]}"
  notify "Nod Backup fehlgeschlagen" "Betroffen: ${failed[*]} – siehe $LOG" alert
  exit 1
fi
log "Ende – alle Backups erfolgreich."
