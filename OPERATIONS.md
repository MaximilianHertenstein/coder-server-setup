# Betrieb und Wartung

Für Fehlerbilder siehe [TROUBLESHOOTING.md](TROUBLESHOOTING.md), für
Datensicherung und Rückweg [RESTORE.md](RESTORE.md), für Coder-CLI und
Deployment [AGENTEN.md](AGENTEN.md).

## 1. Ablage und Einstellungen

Das Repo ist die Quelle. `setup-coder.sh` erzeugt den Stack unter
`/opt/coder` und die zugehörigen Systemdateien. Ein `git pull` allein
ändert den Server nicht. Beim nächsten Setup ersetzt `write_managed`
abweichende Dateien atomar. Dauerhafte Änderungen gehören ins Repo
oder in ein dafür vorgesehenes eigenes Drop-in.

Vorrang: Umgebung beim Aufruf → `setup.conf` → Skript-Defaults.
`setup.conf.example` nennt die sechs erlaubten Schlüssel. `ACME_EMAIL`
ist Pflicht, `DOMAIN_CODER` hat den Schulserver als Default.
Versionen und `CODER_ALLOW_DOWNGRADE` werden nur per Umgebung gesetzt.
Eigene Werte nach `sudo` übergeben, z. B.:

```bash
sudo env DOMAIN_CODER=coder.beispiel.de ACME_EMAIL=admin@beispiel.de ./setup-coder.sh
```

## 2. Dateien

| Wo | Was |
|---|---|
| `/opt/coder/docker-compose.yml`, `caddy/`, `prometheus/`, `grafana/provisioning/` | Stack, TLS, Alarmregeln, Datasource und Dashboard „Server-Last“ |
| `/opt/coder/.env`, `/opt/coder/oidc.env` | Geschützte Zugangsdaten (`root:root`, `600`); das Setup überschreibt vorhandene Werte nicht. |
| `/opt/coder/versions.env`, `/opt/coder/.maintenance.lock` | Downgrade-Schutz und Wartungs-Lock |
| `/opt/coder/backup.sh`, `reset-coder.sh`, `workspace-egress.sh`, `pull-workspace-images.sh` | Vom Setup installierte Skripte |
| `/opt/coder/lib/` | Gemeinsame Prüfungen für `.env`, Compose-Volumes und OIDC |
| `/etc/coder-maintenance/config.token` | Coder-Token und Prüfsummen der Wartungsschlüssel (`root:root`, `600`). Separat vom Datenbank-Backup. |
| `/etc/ssh/sshd_config.d/01-coder.conf`, `/etc/fail2ban/jail.d/10-coder-sshd.local`, `/etc/docker/daemon.json` | [Host-Härtung](SECURITY.md); fremde `daemon.json` bleibt erhalten. |
| Cron, systemd und Logrotate | [Automatische Aufgaben](#9-automatische-aufgaben) |

Caddy und Prometheus haben Verzeichnis-Mounts. So sehen sie beim Reload
auch atomar ausgetauschte Dateien; ein Einzeldatei-Mount hielte den alten
Inode fest. Compose, Caddyfile und Prometheus-Regeln werden vor dem
Austausch validiert.

## 3. IServ-OIDC

IServ ist aktiv. Nur der Coder-Dienst liest bei aktivem OIDC
`/opt/coder/oidc.env` als `env_file`. Die Compose-Datei enthält nur den
Pfad. Die lokale Passwort-Anmeldung bleibt aktiviert.

1. Redirect-URI beim IServ-Admin hinterlegen:
   `https://coder.ghse-unterricht.de/api/v2/users/oidc/callback`.
   Beim Client **Autorisierungs-Code** und **Erneuerungs-Token** als
   Grant-Typen aktivieren; **Client-Anmeldedaten** und **Passwort**
   bleiben aus. Das Client-Geheimnis wird trotzdem beim
   Code-Austausch verwendet.
2. `sudoedit /opt/coder/oidc.env`: `CODER_OIDC_CLIENT_ID` und
   `CODER_OIDC_CLIENT_SECRET` eintragen. Einfache Anführungszeichen aus
   der Vorlage beibehalten; ein `'` im Secret wird abgelehnt.
   `OIDC_INTERNAL_HOST=10.0.0.1` erlaubt Discovery im Schulnetz.
   Die Egress-Ausnahme gilt nur fürs Compose-Netz zu `10.0.0.1:443`.
3. Im Repo `sudo ./setup-coder.sh` ausführen. Dann `/login` und beide
   Login-Wege mit passenden Testkonten prüfen.

`OIDC_ENABLED=auto` aktiviert OIDC, wenn beide Zugangsdaten gesetzt
sind. Nur eine Angabe ist ein Fehler. `true` verlangt beide; `false`
deaktiviert OIDC und behält die Werte. Bei Startschleife durch IServ:
`false` setzen, Setup ausführen und danach die Ursache klären.

Issuer ist `https://ghse.de`, Scopes sind `openid,profile,email`. Coder
verwendet `preferred_username`, `name` und `email` und verlangt
`email_verified`. Neue Konten landen als `member` in der
Default-Organisation. Es gibt keine Domain-Einschränkung oder
Gruppen-/Rollensynchronisierung. Gleiche E-Mail-Adressen verknüpfen
lokale Konten nicht automatisch. Eine bewusste Kontoumstellung auf OIDC
entfernt die lokale Anmeldung **für dieses Konto**.

**Secret rotieren:** Am selben IServ-Client neues Secret erzeugen,
`oidc.env` mit `sudoedit` aktualisieren, Setup ausführen und Login
prüfen. Erst dann das alte Secret widerrufen. Issuer und Client-ID
beibehalten: IServ kann pro Client andere `sub`-Werte vergeben.
Die Rechte bleiben `root:root 600`; Secrets getrennt sichern.

## 4. Start, Stop, Status

```bash
cd /opt/coder
sudo docker compose ps
sudo docker compose up -d
sudo docker compose stop
sudo docker compose logs --tail=100 coder
```

Compose wartet beim Start von Coder auf ein gesundes PostgreSQL.
`stop` behält Netz und Volumes. `docker compose down --remove-orphans`
entfernt Container und Netz. Danach das Setup aus dem Repo starten,
damit Coder das neue Proxy-Subnetz übernimmt. Keine Volumes mit `-v` löschen.

Caddy nach einer gezielten Konfigurationsänderung validieren und
verbindungserhaltend neu laden:

```bash
sudo docker exec coder-caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile &&
  sudo docker exec coder-caddy caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
```

Prometheus liest Änderungen per `sudo docker kill -s HUP coder-prometheus`.
Grafana prüft die Dashboard-JSON alle 30 Sekunden. Das Setup startet
Grafana nur neu, wenn die YAML-Datei der Datenquelle oder des Dashboard-
Providers neuer als der laufende Container ist.

## 5. Gesundheit prüfen

```bash
cd /opt/coder
sudo docker compose config --quiet
sudo docker compose ps
sudo docker inspect -f '{{.State.Health.Status}}' coder-postgres
curl -sS -o /dev/null -w '%{http_code}\n' --max-time 10 https://coder.ghse-unterricht.de/healthz
getent hosts setup-probe-$RANDOM.coder.ghse-unterricht.de
```

Erwartet: sieben Stack-Container, PostgreSQL `healthy`, HTTPS `200` und
ein Wildcard-DNS-Treffer. Für die Workspace-Abnahme zusätzlich die URL
aus einem Workspace erreichen und eine echte App-URL im Schulnetz öffnen.
Die Docker-GID in `getent group docker` muss in `docker inspect -f
'{{json .HostConfig.GroupAdd}}' coder` vorkommen.

| Wann | Prüfung |
|---|---|
| Täglich | Backup-Datei und Zeitstempel in `/opt/coder/node-textfile/coder_backup.prom` |
| Nach Neustart | Container, Postgres `healthy`, HTTPS `200`, `coder-egress-firewall` |
| Regelmäßig | `sudo ufw status numbered`, `sudo fail2ban-client status sshd`, Zertifikatslaufzeit und [TLS-Budget](SECURITY.md#3-tls-und-sni) |
| Pro Semester und nach Coder-Major-Update | [Restore-Probe](RESTORE.md) |

## 6. Logs und Monitoring

| Quelle | Ort |
|---|---|
| Stack | `sudo docker compose -f /opt/coder/docker-compose.yml logs --tail=100 coder postgres caddy` |
| Backup und Image-Pull | `/var/log/coder-backup.log`, `/var/log/coder-image-pull.log` (wöchentliche Rotation) |
| Host | `journalctl -u ssh`, `-u fail2ban`, `-u cron`, `-u unattended-upgrades` |

Prometheus (`9090`), node-exporter (`9100`) und Grafana (`3001`) binden
nur an Loopback. Grafana aus einem Netz mit SSH-Zugang öffnen:

```bash
ssh -N -L 127.0.0.1:3001:127.0.0.1:3001 BENUTZER@10.16.1.13
```

Im Browser `http://127.0.0.1:3001`, Benutzer `admin`. Bei langsamen
Starts „Provisioner: Warteschlange und Build-Dauer“ mit „Provisioner:
laufende Jobs“ vergleichen. Steigt die Wartezeit, während alle sechs
Daemons belegt sind, warten Builds auf einen freien Daemon. Dauern die
Builds selbst lange, CPU-Drosselung, iowait und I/O-Druck (PSI) prüfen.
Ohne messbaren Zähleranstieg im Fünf-Minuten-Fenster bleibt die jeweilige
p95-Linie leer. „Arbeitsspeicher je Workspace“ zeigt den Verbrauch in
Prozent des jeweiligen Containerlimits.

Prometheus zeigt unter `http://127.0.0.1:9090/alerts` drei Regeln:
Coder nicht erreichbar, Root-Partition unter 10 % frei, Backup älter
als 25 Stunden. Der Mailkanal über Grafana/IServ-SMTP steht noch aus
([offene Aufgaben](README.md#offene-punkte--wer-macht-was)).

## 7. Wartung

**Fenster:** Erster Samstag im Monat, 09:00 Uhr. Kritische Updates nach
Unterrichtsende vorziehen. Setup, Backup und Reset teilen den Wartungs-Lock
in `/opt/coder`; Lock-Timeout nach 300 Sekunden ergibt Exit 75.

### Stack und Docker aktualisieren

1. Repo-Stand notieren und Backup prüfen.
2. Für einen Versionswechsel den Pin in `setup-coder.sh` bzw. die
   Umgebungsvariable setzen und `sudo ./setup-coder.sh` ausführen.
3. Bei Exit 0 die [Betriebschecks](#5-gesundheit-prüfen) wiederholen.
   Bei einem Fehler erst die Ursache prüfen; alte Images für den Rückweg
   behalten.

Vor einem Coder-Versionswechsel sichert das Setup ein vorhandenes
DB-Volume. Schlagen Inventur oder Backup fehl, hält es vor
Versionsmarkierung und Stack-Start an. Vor `compose up` markiert es die
Version, die schon migriert haben könnte. `versions.env` ist kein
Gesundheitsnachweis. Ein Downgrade braucht einen geprüften Datenbankstand
und [Restore-Plan](RESTORE.md#versionen-und-wiederholung).

Setup und Reset erwarten das Compose-Projekt `coder`. Bei abweichenden
Volume-Namen oder Labels zuerst `COMPOSE_PROJECT_NAME`, `COMPOSE_FILE`
und `sudo docker volume ls` prüfen. Auch eine umbenannte Kopie mit
denselben Compose-Labels stoppt den Lauf. Vor der Klärung nichts löschen.

Caddy (`2.11`) und PostgreSQL (`18-alpine`) bekommen Patches beim Pull.
Coder und die Monitoring-Images sind exakt gepinnt. PostgreSQL 18
mountet sein Volume unter `/var/lib/postgresql`. Ein Major-Wechsel
braucht Dump/Restore; fahre ihn getrennt von einem Coder-Major-Update.

Docker-Engine und Compose werden manuell aktualisiert. Der Neustart
von `dockerd` kann laufende Workspaces unterbrechen:

```bash
sudo apt-get update
sudo apt-get install --only-upgrade docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

### Wartungszugang ohne Schülernamen

Das Setup installiert den Dienst. Bis zur Freigabe antwortet er mit
HTTP 404. Verwende für die Wartung ein separates Betriebssystemkonto
ohne Zugriff auf deine Coder-Sitzung, SSH-Schlüssel, Klassenlisten,
Backups oder GitHub-Zugangsdaten. Siehe [Zugriffsgrenzen](SECURITY.md#wartungszugang).

**1. Im Wartungskonto** im Repo ausführen:

```bash
./tools/maintenance.sh keygen read
```

Das Skript zeigt nur die SHA-256-Prüfsumme. Der zufällige Schlüssel bleibt
unter `~/.config/coder-maintenance/` (bzw. `$XDG_CONFIG_HOME/coder-maintenance/`).
Ein erneuter Aufruf zeigt dieselbe Prüfsumme. Für einen Testserver vor
allen Aufrufen `MAINTENANCE_URL` auf dessen HTTPS-Ursprung setzen.

**2. Als Betreiber** in deiner eigenen, privaten Sitzung am Schulserver
anmelden. Erzeuge als Coder-Owner einen Token mit genau diesem Scope:

```bash
coder login https://coder.ghse-unterricht.de
coder tokens create --name wartung-$(date +%Y%m%d-%H%M%S) \
  --lifetime 90d --scope coder:workspaces.operate
```

**3. Auf der Schul-VM** per SSH die Prüfsumme aus Schritt 1 einsetzen.
Den Coder-Token aus Schritt 2 nur an der verdeckten Eingabe einfügen.
Er gehört weder in den Chat noch ins Wartungskonto.

```bash
sudo /opt/coder/maintenance-access.sh configure LESEHASH
```

**4. Im Wartungskonto** prüfen:

```bash
./tools/maintenance.sh health
./tools/maintenance.sh templates
./tools/maintenance.sh workspaces
```

`health` zeigt Coder-Version, CPU, RAM, Backup-Alter und Provisioner.
Fehlende Messwerte erscheinen als `null`. Prüfe auch `workspaces`:
Erst diese Abfrage testet den Coder-Token. HTTP 401 bedeutet ungültiger
Wartungsschlüssel, 502 kann auf einen abgelaufenen Coder-Token hinweisen.

**Änderungen für eine Stunde freigeben:** Im Wartungskonto mit
`./tools/maintenance.sh keygen write` eine zweite Prüfsumme erzeugen.
Auf der Schul-VM `sudo /opt/coder/maintenance-access.sh grant SCHREIBHASH`
ausführen. Das erlaubt Änderungen an allen sieben Unterrichts-Templates
auf Workspace-Ebene. Nur den beauftragten Workspace bearbeiten:

```bash
./tools/maintenance.sh workspaces
./tools/maintenance.sh update WS-ID REVISION
./tools/maintenance.sh workspaces
```

`WS-ID` und `REVISION` durch `id` und `revision` der aktuellen Zeile ersetzen.
`update` übernimmt die aktive Version bei einem gestoppten Workspace.
`start` verlangt einen aktuellen, gestoppten Workspace, `stop` einen
laufenden. `requested` bestätigt nur den Auftrag. Vor jeder weiteren
Aktion den Status erneut prüfen, auch bei HTTP 409 oder Verbindungsabbruch.

**Auf der Schul-VM widerrufen und nachsehen:**

```bash
sudo /opt/coder/maintenance-access.sh revoke  # nur Schreibzugriff entziehen
sudo journalctl -u coder-maintenance.service   # Auftrag und Annahme durch Coder
sudo journalctl -t coder-maintenance           # Freigaben und Widerrufe
sudo /opt/coder/maintenance-access.sh disable # gesamten Wartungszugang sperren
```

Bereits angenommene Builds laufen weiter. Bei Stilllegung den Coder-Token
zusätzlich als Betreiber mit `coder tokens rm <id>` widerrufen. Zum Erneuern
Schritte 2 bis 4 wiederholen und den alten Token widerrufen. `configure`
entzieht die Schreibfreigabe. Ein neuer Coder-Token ändert die Pseudonyme.
Bei Verlust eines Wartungsschlüssels den Zugang sperren und vor `keygen`
die betroffene Schlüsseldatei aus dem Wartungskonto entfernen.

### Grafana-Passwort rotieren

1. `sudo /opt/coder/backup.sh` ausführen.
2. Passwort über stdin setzen:

   ```bash
   read -rs -p 'Neues Grafana-Passwort: ' NEU; echo
   printf '%s\n' "$NEU" | sudo docker exec -i coder-grafana \
     grafana cli --homepath /usr/share/grafana admin reset-admin-password --password-from-stdin
   unset NEU
   ```

3. Nach Erfolg in `/opt/coder/.env` **nur** `GRAFANA_ADMIN_PASSWORD`
   angleichen, über eine geschützte Tempdatei atomar ersetzen (`600`).
   Im Passwort-Manager sichern. `GF_SECURITY_ADMIN_PASSWORD` wirkt nur
   beim ersten Start; das nächste vollständige `up -d` kann Grafana
   mit dem neuen Env-Wert neu erstellen.

### Komplett-Reset

`sudo /opt/coder/reset-coder.sh` ist destruktiv. Es löscht Coder-DB,
Grafana-Daten, Prometheus-Historie, `.env` und `versions.env`.
Backups und Caddy-Zertifikate bleiben. Workspace-Daten vorab separat
sichern und die Container inventarisieren.

Das Skript verlangt ein Terminal. Es bricht bei unlesbarer Inventur,
fremden Containern oder fremder Belegung eines zu löschenden Volumes
vor `compose down` ab. Nach erfolgreichem Backup verlangt es `RESET`.
Danach prüft es Projekt, Container und Volume-Liste erneut.
Bei fehlgeschlagenem Backup darf nur der Betreiber mit `--force` und
`RESET-OHNE-BACKUP` löschen. `--force` übergeht die Inventur nicht.
Danach im Repo `sudo ./setup-coder.sh` ausführen. Üben nur auf der
Test-VM.

## 8. Backup

`sudo /opt/coder/backup.sh` schreibt einen gzip-komprimierten
`pg_dump` nach `/opt/coder/backups/`. Das Verzeichnis hat Modus `700`,
die Dateien `600`. Namenskollisionen erhalten einen Zähler-Suffix.
`gzip -t` und der SQL-Header sind Pflicht; eine ungewöhnlich kleine
Datei löst eine Warnung aus. Unter 500 MiB frei bricht der Lauf ab.
Die Rotation behält alle Dumps der letzten 14 Tage und mindestens die
sieben neuesten. Erst nach einem geprüften Dump ersetzt das Skript
`coder.env` durch eine geprüfte Kopie der `.env`. Fehlt die Datei, ist
sie ein Link oder scheitert die Prüfung, bleibt der SQL-Dump erhalten.
Der Lauf meldet einen Fehler, die letzte Kopie und der Zeitstempel im
Monitoring bleiben erhalten. `.env` prüfen und das Backup wiederholen.

`BackupStale` misst die letzte erfolgreiche lokale Sicherung. Ein Fehler
beim Schreiben der Metrik macht einen geprüften Dump nicht ungültig.
Der Dump deckt keine Workspace-Volumes ab. Geplant sind ein Proxmox-
Backup auf anderem Storage/Host und ein monatlicher `rsync`-Pull auf
eine verschlüsselte externe Platte. Bis dahin kann ein Plattenverlust
DB und lokale Kopien zugleich treffen. [Wiederherstellung prüfen](RESTORE.md).

## 9. Automatische Aufgaben

Zeiten in `Europe/Berlin`.

| Wann | Was |
|---|---|
| 01:00 | `/etc/cron.d/coder-backup` |
| 02:00 | geplantes Proxmox-Backup (vzdump/PBS); für den Gast-Agenten braucht die VM den virtio-Serial-Channel |
| 03:00 | automatischer Reboot, wenn Debian-Sicherheitsupdates ihn erfordern (`52-coder-reboot`); Prüfungsphasen vorher abstimmen |
| 04:30 | `coder-image-pull.timer` lädt die `latest`-Layer für SQL, Python, Pandoc/Typst, HTML/CSS, Java, C++ und Java mit IntelliJ vor |
| Bei Boot und Setup | `coder-egress-firewall.service` setzt die Egress-Regeln nach Docker |

Prüfen mit `systemctl is-active cron`, `systemctl status
apt-daily-upgrade.timer` und `systemctl list-timers coder-image-pull.timer`.
Nach einem Reboot die [Betriebschecks](#5-gesundheit-prüfen) ausführen.

## 10. Tests

[Lokale Tests](AGENTS.md#tests) und [Testhost-Abnahme](AGENTEN.md#4-setup-und-templates-testen).

## 11. Inbetriebnahme am Zielserver

`coder.ghse-unterricht.de` und `*.coder.ghse-unterricht.de` zeigen auf
`93.240.138.109`. Der Schul-Proxy leitet 80/443 an `10.16.1.13` weiter.
Bei einem Umzug mit dem Netzwerkadmin HTTP-01-Challenges, TLS-Passthrough
per SNI und WebSocket-Verbindungen prüfen. SSH bleibt im Schulnetz.
Der Betreiber hat keinen DNS-Zugang. [DNS-01-Fallback](SECURITY.md#3-tls-und-sni).

Vor Erstlauf prüfen: freie Listener (`ss -ltnp`), `sudo sshd -T` und
eventuell vorgegebene Firewall-Regeln, freien Speicher und Netz. Zur
Registry-Prüfung per GET (HEAD kann 405 liefern): Docker-Token-Endpunkt
`https://auth.docker.io/token?service=registry.docker.io` erwartet 200,
`https://ghcr.io/v2/` ohne Login 401.

### Erstkonto und Abnahme

Vor Freigabe der URL das Erstkonto im Browser anlegen oder über
`CODER_FIRST_USER_EMAIL`, `CODER_FIRST_USER_USERNAME` und optional
`CODER_FIRST_USER_FULL_NAME` an das Setup übergeben. Im Terminal fragt
das Setup das Passwort verdeckt ab; Enter ohne Wert überspringt die
Anlage. Ohne Terminal `CODER_FIRST_USER_PASSWORD_FILE` auf eine
geschützte einzeilige Datei setzen, anschließend die Datei entfernen.
Ein zweites Owner-Konto verhindert, dass die Administration an einem
Zugang hängt.

Nach DNS-Freigabe das Setup wiederholen. Die [Betriebschecks](#5-gesundheit-prüfen)
und das erste Backup prüfen. Eine echte Workspace-App vom Schulnetz aus
aufrufen: Wildcard-DNS und On-Demand-Zertifikat, Agent-Verbindung und
Hairpin testen. Ergebnisse mit offenen Abnahmen im
[README](README.md#offene-punkte--wer-macht-was) abgleichen.

## 12. Klassenarbeiten ohne KI

Die [Sperre von KI-Agenten](SECURITY.md#7-weitere-entscheidungen) gilt
auch außerhalb von Klassenarbeiten. In der Prüfung muss zusätzlich
der Prüfungsrechner auf die erlaubten Programme und Seiten begrenzt
sein.

### Offline auf verwalteten Windows-Rechnern

Wenn Coder für die Arbeit nicht erforderlich ist, den
[IServ-Prüfungsmodus (Windows)](https://doku.iserv.de/modules/computer/#prufungsmodus-windows)
auf Rechnern der IServ-Domäne nutzen. Er sperrt Internet und andere
Netzwerkdienste, einschließlich Coder. Die Lehrkraft legt die Aufgaben
in `Assignment` ab (Laufwerk `G:`); die Schüler speichern in `Return`
(Laufwerk `H:`). Editor und benötigte Laufzeit vorher lokal bereitstellen.

Mit einem Testkonto am Prüfungsrechner prüfen: Aufgabe öffnen, mit der
freigegebenen Software bearbeiten, nach erneuter Anmeldung am selben
Rechner wieder öffnen und als Lehrkraft die Abgabe lesen. Eigene
Datenträger lassen sich mit dem IServ-Modus allein nicht ausschließen.
Nach dem Speichern alle Prüflinge abmelden und den Modus aufheben.

### Klassenarbeit mit Coder

Eigene Prüfungskonten, frische Workspaces und einen getrennten
Prüfungszugang vorsehen. Der verwaltete Schulrechner darf nur die
Prüfungsumgebung öffnen. Normale Workspaces und deren Dateien gehören
nicht in die Prüfung. Für jeden Prüfungs-Workspace ausgehenden Zugriff
auf den vorgesehenen Coder-Endpunkt begrenzen; Werkzeuge und Aufgaben
vorab bereitstellen. Das KI-Gateway muss aus sein.

Alte Workspaces vorher mit
[`exam-workspaces.sh`](tools/README.md#klausur-alte-workspaces-überwachen)
erfassen: Snapshot anlegen, laufende alte Workspaces stoppen,
Autostart-Pläne entfernen und `watch` mit Log ab Snapshot laufen
lassen. Der Watcher meldet protokollierte Starts mit Konto, IP und Workspace.
Neue Prüfungs-Workspaces erst nach dem Snapshot anlegen. Vorher muss
`status` für die alten Workspaces `laufend/startend: 0, mit Autostart: 0`
melden; `stop` ohne `--apply` zeigt die Auswahl nur an. Wer hart
sperren will, sperrt die alten Konten für die Prüfungszeit
(`coder users suspend <konto>`) und aktiviert sie danach wieder; ohne
diesen Schritt bleibt die Überwachung eine Erkennung, keine Sperre.

Die erlaubten Ausführungswege hängen vom Fach ab. Freie Shell, SSH,
Portweiterleitung und Installation zusätzlicher Erweiterungen oder
Programme müssen gesperrt sein. Ausgeblendete Schaltflächen reichen
nicht. Coder Browser-only benötigt eine Lizenz und ersetzt keine Sperre
der Shell im Webeditor.

Vor Freigabe mit einem Schüler-Testkonto im Prüfungsraum abnehmen:
Aufgabe öffnen, die erlaubten Programme ausführen, speichern,
wiederanmelden und Abgabe aus Lehrersicht prüfen. Externe Websites und
KI-Dienste, normale Workspaces, andere Prüfungs-Workspaces sowie die
gesperrten Zugänge jeweils tatsächlich aufrufen und Ablehnung prüfen.

## 13. Unterrichts-Workspaces ohne Internetzugang

Die aktiven Unterrichts-Templates brauchen Caddy per HTTPS und
`coder-workspace-relay.socket` zum Start. `coder-package-relay.socket`
ermöglicht Paketinstallationen. Vor dem ersten Rollout das Server-Setup
ausführen. Ein neuer Image-Tag allein erfordert keinen neuen Setup-Lauf.
Für `java-intellij` vor dem ersten Push und bei jedem IDE-Wechsel
[das passende Backend installieren](https://github.com/MaximilianHertenstein/coder_templates/tree/main/java-intellij#installation-auf-dem-docker-host).
Alte Versionen behalten, solange Workspaces sie verwenden.

Vor dem Push des Template-Repos die [Vorabprüfung](tools/README.md#rollout-vorabprüfung)
auf dem Schulserver ausführen. Die CI aktiviert geänderte Templates direkt.
Jedes Template verwendet den festen Image-Tag aus seiner `VERSION`-Datei.
Die Tags dürfen sich je nach Template unterscheiden. Der [nächtliche
Download](#9-automatische-aufgaben) von `latest` lädt nur die Layer vor.

Jeder laufende Unterrichts-Workspace bekommt ein eigenes internes Docker-Netz.
[Dockers Standardpools](https://docs.docker.com/engine/network/#subnet-allocation)
vergeben große Subnetze. Sind alle verfügbaren Netze belegt, bricht der
Workspace-Start mit „all predefined address pools have been fully
subnetted“ ab. Das Setup ergänzt deshalb `default-address-pools` in
`/etc/docker/daemon.json` (Standard `198.18.0.0/16`, `/24` pro Workspace,
256 Netze). Bei laufenden Containern startet das Setup Docker nicht
automatisch neu. Jeder Setup-Lauf meldet einen Fehler, solange der
Daemon den eingetragenen Pool noch nicht verwendet. Dann im Wartungsfenster
`sudo systemctl restart docker` ausführen und das Setup wiederholen.
Stack und Workspace-Netze danach mit der [Vorabprüfung](tools/README.md#rollout-vorabprüfung)
und den [Betriebschecks](#5-gesundheit-prüfen) abnehmen.

Die Schul-VM hat `10.0.0.0/8` direkt am LAN-Interface. Docker
überspringt Subnetze, die mit On-Link-Routen oder Nameservern
kollidieren. Im Pool `10.201.0.0/16` bleiben dort keine Netze übrig;
der Daemon kann die Default-Bridge nicht anlegen. Das Setup weist
auch Teilüberlappungen vor dem Schreiben ab. `198.18.0.0/16` liegt
im IANA-Benchmarkbereich außerhalb von `10.0.0.0/8`. Ob die Schule
diesen Bereich anderweitig nutzt, vor dem Rollout mit der Schul-IT
klären.

Basis und Subnetzgröße lassen sich einzeln in `setup.conf` oder als
Umgebungsvariablen setzen. Fehlt eine Angabe, übernimmt das Setup den
jeweiligen Wert aus `/etc/docker/daemon.json`. Für die Schul-VM alte
Pool-Angaben in `setup.conf` entfernen oder auf `198.18.0.0/16` und `24`
ändern, damit der nächste Lauf den alten Pool nicht wieder einträgt.
Das Setup unterstützt genau einen IPv4-Pool in `10.0.0.0/8`,
`192.168.0.0/16` oder `198.18.0.0/15` mit mindestens 128 Netzen. Der
Bereich darf nicht im Schulnetz liegen. Docker nummeriert bestehende
Netze bei einem Poolwechsel nicht um; auch die alten SSH-DENY-Regeln
bleiben bestehen. Das Setup liest das aktuelle Subnetz von `coder_default`
für `CODER_PROXY_TRUSTED_ORIGINS` aus.

Je Template zunächst einen Test-Workspace starten. Editor,
Dateibrowser, Unterrichtscode und private App-Ports prüfen. Im
Browser die Installation einer zusätzlichen Test-Erweiterung
prüfen. Im Container muss `eth0` im internen Netz stehen, ohne
Default-Route und ohne DNS nach außen; externe Adressen dürfen nicht
erreichbar sein. `network_mode = "none"` ist untauglich, weil Tailscale
das Netz dann für „down“ hält und coderd den Agenten nicht erreicht.
Anschließend den Versionswechsel an
einem gestoppten Workspace prüfen: Dateien, `START_HIER.md`,
Einstellungen und bestehende Maven-Dateien bleiben erhalten. Siehe
[Workspace-Update](tools/README.md#workspaces-auf-eine-neue-template-version-heben).

Bibliotheken kommen auf zwei Wegen: mit dem Image (Python derzeit nur
Standardbibliothek, Java ein vorbereitetes Maven-Repository) oder zur
Laufzeit über den Paket-Proxy. Er erlaubt HTTPS-Tunnel auf Port 443 zu
PyPI und Maven Central. Andere Anfragen erhalten 403. Die Allowlist steht in
`/etc/coder-package-proxy.conf`. Im Workspace zeigt `HTTP(S)_PROXY` auf
`127.0.0.1:3128`, davor liegt ein Socat auf dem lesend eingebundenen
`/run/coder-package-relay/proxy.sock`. Java ab `v4` und Java mit IntelliJ
ab `v1` setzen den Proxy in `/opt/maven/conf/settings.xml`.

Im Workspace prüfen:

```bash
pip install --no-cache-dir six
curl -sS -o /dev/null -w '%{http_code}\n' https://pypi.org/simple/six/
curl -sS -o /dev/null -w '%{http_connect}\n' https://example.com/ # Proxy-CONNECT: 403
curl --noproxy '*' -sS --max-time 3 https://example.com/ 2>&1 | tail -n 1  # kein Weg
```

Für Java `mvn dependency:get -Dartifact=...` ohne `-o` mit einer noch
nicht vorhandenen Bibliothek testen. Ein neuer Paketquelle-Host
braucht einen Eintrag in der Allowlist, `systemctl reload
coder-package-proxy` und einen Template-Test.

Alte Template-Versionen und bisherige Archive behalten ihre
Netzanbindung, bis ihre Nutzung unterbunden oder sie umgestellt sind.

## 14. KI-Gateway abschalten und prüfen

Das Setup schreibt in den Dienst `coder` der Compose-Datei
`CODER_AI_GATEWAY_ENABLED=false` und
`CODER_AI_GATEWAY_ALLOW_BYOK=false`. Beides sind Startwerte von
`coderd`; sie lassen sich nicht über die API ändern. Änderungen also
auf dem Host, danach nur den Coder-Dienst neu erzeugen:

```bash
sudo grep -n 'AI_GATEWAY' /opt/coder/docker-compose.yml
cd /opt/coder && sudo docker compose up -d coder
docker exec coder printenv CODER_AI_GATEWAY_ENABLED CODER_AI_GATEWAY_ALLOW_BYOK
curl -fsS "https://${DOMAIN_CODER}/healthz"
```

Fehlt eine Zeile, vor dem Neustart unter `environment` ergänzen und die
Compose-Datei vorher sichern. PostgreSQL und Workspace-Volumes bleiben
unberührt; laufende Agenten verbinden sich neu. Bereits gespeicherte
BYOK-Schlüssel bleiben in der Datenbank, sind ohne Gateway aber wirkungslos;
nichts löschen.

Gegenprobe über die API mit einem Admin-Token:

```bash
curl -sS -H "Coder-Session-Token: $TOKEN" \
  "https://${DOMAIN_CODER}/api/v2/deployment/config" |
  jq -r '.options[] | select(.name == "AI Bridge Enabled" or .name == "AI Bridge Allow BYOK") | "\(.name) = \(.value)"'
```

Erwartet: `false` für beide. Die Namen stammen aus der abgekündigten
AIBridge-Bezeichnung; `AI Bridge Enabled` entspricht dem AI Gateway.
