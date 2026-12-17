# Wiederherstellung

Das Setup kopiert diese Anleitung nach `/opt/coder/RESTORE.md`.
**Restore-Proben nur auf einer isolierten VM mit Testdaten.** Ein
Produktionsrestore braucht ein vereinbartes Wartungsfenster.

## Was im Backup steckt

| Wiederherstellbar | Quelle |
|---|---|
| Coder-Datenbank | `/opt/coder/backups/coder_*.sql.gz` |
| PostgreSQL-/Grafana-Zugangsdaten | separate `.env`-Kopie `/opt/coder/backups/coder.env`, beim Backup aktualisiert |
| Stack-Konfiguration und provisioniertes Grafana-Dashboard | Setup aus dem Repo |
| IServ-OIDC | `/opt/coder/oidc.env` aus separat gesicherten Werten (`root:root 600`); Issuer und Client-ID beibehalten. |
| Workspace-Homes | Docker-Volumes; auf neuer VM nur aus einer separaten Sicherung, geplant über Proxmox/PBS |

Der SQL-Dump enthält keine Workspace-Dateien, Zertifikate,
Prometheus-Historie oder in Grafana selbst angelegte Dashboards.
Dashboards separat exportieren. Caddy stellt Zertifikate neu aus; viele
Wiederholungen können das ACME-Limit für denselben Namen erreichen.
Lokale Backups liegen auf derselben Platte. Ziel nach eingerichtetem
und geprüftem VM-Backup: höchstens ein Schultag Verlust bei Homes.

## Vorbereitung

- Frische Debian-13-VM mit dem getesteten Repo-Stand und einer vom
  Schulserver getrennten Testadresse. Dump mit `gzip -t` prüfen und
  plausiblen Stand wählen. Gleiche PostgreSQL-Major-Version verwenden.
- Für eine geplante Probe **vor** `backup.sh` auf dem Test-Quellsystem
  eine Sonde setzen. `AAAA-MM-JJ` ist das Datum des Probe-Dumps:

  ```bash
  sudo docker exec -i coder-postgres psql -v ON_ERROR_STOP=1 -U coder -d coder \
    -c "CREATE TABLE IF NOT EXISTS restore_probe(id serial primary key, marker text)" \
    -c "DELETE FROM restore_probe WHERE marker='RTO-PROBE-AAAA-MM-JJ'" \
    -c "INSERT INTO restore_probe(marker) VALUES ('RTO-PROBE-AAAA-MM-JJ')"
  ```

- Bei einem alten Dump ohne Sonde bekannte Daten aus genau diesem
  Sicherungsstand unabhängig prüfen, etwa erwartete Konten und
  Workspaces. Eine fehlende Sonde zählt bei einer geplanten Probe als
  Fehler. Bei Proben mit temporärem Postgres auf ein erfolgreiches
  `SELECT 1` warten; `pg_isready` kann schon den Init-Server sehen.

## Pfad A – Dump und originale `.env`

1. **Vor dem Setup** die gesicherte `.env` auf der Ziel-VM installieren:

   ```bash
   sudo install -d -o root -g root -m 700 /opt/coder
   sudo install -o root -g root -m 600 /pfad/zur/coder.env /opt/coder/.env
   ```

2. `sudo ./setup-coder.sh` ausführen. Postgres und Grafana übernehmen
   beim ersten Start diese Werte. Die `.env` danach nicht austauschen:
   dadurch ändern sich ihre gespeicherten Passwörter nicht.
3. Nur den Ziel-Coder stoppen:
   `sudo docker compose -f /opt/coder/docker-compose.yml stop coder`.
   In derselben Bash den tatsächlichen Dump-Pfad setzen und prüfen:

   ```bash
   set -o pipefail
   DUMP=/pfad/zum/coder_YYYY-MM-DD_HHMMSS.sql.gz
   gzip -t -- "$DUMP"
   ```

   Erst nach erfolgreichem `gzip -t` weiter.
4. **Der Import ersetzt die Datenbank `coder` auf dem Ziel.**
   `sudo docker exec coder-postgres dropdb -U coder --if-exists coder && sudo docker exec coder-postgres createdb -U coder -O coder coder && zcat "$DUMP" | sudo docker exec -i coder-postgres psql -v ON_ERROR_STOP=1 -U coder -d coder`

   **STOPP bei Exit ≠ 0**: Schritt 5 NICHT ausführen, kein `up -d`.
   Die `&&`-Kette, `pipefail` und `ON_ERROR_STOP=1` verhindern, dass
   ein Teilerfolg des Imports als Erfolg gilt.
5. **Liveness ≠ wiederhergestellte Daten.** Die Probe aus dem Dump
   muss `1` liefern:

   ```bash
   sudo docker exec coder-postgres psql -v ON_ERROR_STOP=1 -U coder -d coder -tAc "SELECT count(*) FROM restore_probe WHERE marker='RTO-PROBE-AAAA-MM-JJ'"
   ```

   Bei `0`, mehr als `1` oder SQL-Fehler: **Restore NICHT anerkennen**,
   rot bleiben und Dump bzw. Probe prüfen. Erst nach bestandener
   Datenprüfung den Stack mit `sudo docker compose -f /opt/coder/docker-compose.yml up -d`
   starten. Postgres `healthy`, HTTP 200 über den vorgesehenen Zugang
   und Bestandsdaten nach dem Dashboard-Login prüfen.
   `SELECT 1`/`/healthz` allein sind **keine** Restore-Bestätigung.
6. Wiederherstellungszeit (RTO), Versionen, Dump-Alter, Datenprobe und
   Login dokumentieren.

## Pfad B – Dump ohne `.env`

Auf frischer VM das Setup ohne alte `.env` ausführen. Es erzeugt
passende neue Passwörter; ein `pg_dump` enthält keine Rollenpasswörter.
Bei Pfad A Schritt 3 einsteigen. Verifikation + RTO wie Pfad A Schritt 5–6.
Grafana-Zugang aus der neuen `.env`; bei Bedarf
[Passwort rotieren](OPERATIONS.md#grafana-passwort-rotieren).

## Versionen und Wiederholung

Coder migriert das Schema beim Start. Für einen Restore die zum Dump
passende Coder-Version verwenden. Das Setup prüft Downgrade-Schutz
erneut unter dem Wartungs-Lock. Fehler bei der DB-Volume-Abfrage halten
es vor der Versionsmarkierung an. `versions.env` nennt eine womöglich
schon gestartete Version. Nicht löschen, um einen Schutz zu umgehen.
Ein bewusstes Zurücksetzen nach Datenbankprüfung und verifiziertem Dump:
`sudo env CODER_ALLOW_DOWNGRADE=yes CODER_VERSION=... ./setup-coder.sh`.

Auf einem vorhandenen Host zuerst Container und Workspace-Volumes
inventarisieren. [Reset](OPERATIONS.md#komplett-reset) reinigt den
Stack; er spielt keinen Dump ein.

Nach jedem Coder-Major-Update und mindestens einmal pro Semester proben.

| Datum | Coder-Version | RTO | Datenprobe = 1 | Login ok |
|---|---|---|---|---|
| 2026-10-01 | v2.36.6, Pfad A auf Test-VM | 1 min 50 s ohne VM-Boot | ja | API geprüft, Browser offen |
| 2026-12-01 | v2.38.11, Import in separatem PostgreSQL-18-Container | nicht gemessen | ja | nicht Teil der Probe |
| 2026-12-16 | v2.38.11, neuer Dump in isoliertem PostgreSQL-18-Container | nicht gemessen | ja, auch Konto- und Workspace-Anzahlen stimmen | nicht Teil der Probe |
| 2026-12-17 | v2.39.7, neuer Dump in isoliertem PostgreSQL-18-Container | nicht gemessen | ja, auch Konto- und Workspace-Anzahlen stimmen | nicht Teil der Probe |

Abnahmen mit VM-Boot und Proxmox-Backup stehen im
[README](README.md#offene-punkte--wer-macht-was).
