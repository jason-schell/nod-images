# nod-images

Baut die Docker-Images für [Nod](https://github.com/n8n-io/nod) (n8n) und stellt eine
Compose-Datei bereit, die direkt in **Portainer CE** als Git-Stack läuft – ohne lokalen Build.

## Wie es funktioniert

- `.github/workflows/build.yml` läuft jeden Sonntag (und manuell über *Actions → Run workflow*).
  Er nimmt den letzten `n8n-io/nod`-Commit, den n8n's eigener *Self-host bundle*-Workflow
  erfolgreich gebaut hat, und baut daraus `nod-server`, `nod-browser`, `nod-workspace` und
  `nod-runtime` (Docker-Proxy mit eingebautem `docker-proxy.mjs`) nach `ghcr.io/jason-schell/…`.
- `scripts/generate-compose.sh` macht aus n8n's offizieller `compose.yaml` die Datei
  `portainer/compose.yaml`: fertige Images mit eindeutigem Tag, keine relativen Pfade,
  Instanzname über `NOD_INSTANCE`, kein Caddy (HTTPS kommt vom Cloudflare Tunnel).
- Ändert n8n die Struktur (neue Services oder Variablen), bricht der Workflow ab, bevor etwas
  veröffentlicht wird. GitHub schickt dann eine Mail, und das Skript wird angepasst.

## Neue Instanz anlegen

1. Variablen mit frischen Geheimnissen erzeugen:
   `scripts/new-instance.sh <name> <port> https://<subdomain>`
   → `~/nod-secrets/nod-<name>.env` (im Passwortmanager sichern, **nie committen**).
2. Portainer → *Stacks* → *Add stack*
   - Name: `nod-<name>`
   - Build method: *Repository*
     - Repository URL: `https://github.com/jason-schell/nod-images`
     - Repository reference: `refs/heads/main`
     - Compose path: `portainer/compose.yaml`
   - *GitOps updates* einschalten (Polling), damit neue Builds automatisch ausgerollt werden.
   - *Environment variables* → *Load variables from .env file* → die Datei aus Schritt 1.
   - *Deploy the stack*.
3. Cloudflare Zero Trust → Tunnel → *Public Hostname*: `<subdomain>` → `http://localhost:<port>`.
4. `https://<subdomain>` öffnen, `NOD_AUTH_TOKEN` aus der Datei eingeben, Modell verbinden.

| Instanz | Port | Adresse |
| --- | --- | --- |
| jason | 4310 | https://nod.jasonschell.dev |
| mama | 4311 | https://nod.swetlanaschell.de |

## Unraid-Setup (Violet)

- **Docker Compose Manager** (Plugin) ist installiert, damit `docker compose` für Nods
  Backup-/Restore-Skripte verfügbar ist. Die Stacks selbst verwaltet weiterhin Portainer.
- **Backup:** `scripts/unraid-nod-backup.sh` liegt auf dem Server als
  `/mnt/user/appdata/nod-backup/nod-backup.sh` (`chmod 700`) und läuft täglich um 03:30 über
  `/boot/config/plugins/dynamix/nod-backup.cron`:
  ```
  30 3 * * * /bin/bash /mnt/user/appdata/nod-backup/nod-backup.sh >/dev/null 2>&1
  ```
  (nach Änderungen an der Cron-Datei `update_cron` ausführen).
  - Sichert jede Instanz mit Nods offiziellem `backup.sh` (Datenbank per `pg_dump` + Volumes)
    nach `/mnt/user/Cache-Backup/nod/<stack>/<datum>/`, behält 7 Stände, Log in `backup.log`.
  - Die Backups enthalten die Geheimnisse der Instanz (`.env`) – nur für root lesbar.
  - Wiederherstellen: siehe Kopf von `scripts/unraid-nod-backup.sh`.
  - Nach Skript-Änderungen hier im Repo die Datei auf dem Server ersetzen.
- **Appdata Backup** (Plugin): Alle `nod-*`-Container stehen auf *Skip*. Das Plugin würde sie
  sonst nachts einzeln stoppen (Nod-Server stürzt ab, weil Postgres unter ihm wegfällt) und
  trotzdem nichts sichern, da die Daten in Docker-Volumes liegen.
  **Bei jeder neuen Instanz deren Container dort ebenfalls auf *Skip* setzen.**

## Hinweise

- Daten liegen in Docker-Volumes `nod-<name>_*`, nicht in appdata (Backup siehe oben).
- Die Nod-Container **nicht** über Watchtower oder CA Auto Update aktualisieren – Updates
  kommen ausschließlich über Git (neuer Tag in `portainer/compose.yaml`).
- Arbeitsspeicher-Grenzen pro Instanz über `NOD_SERVER_MEMORY`, `NOD_BROWSER_MEMORY` und
  `NOD_WORKSPACE_MEMORY` in den Portainer-Variablen.
- Der Port ist nur auf `127.0.0.1` gebunden; erreichbar ist Nod von außen nur über den Tunnel.
