# Fehlerbilder und Diagnose

Erst prüfen, dann ändern. Bei rot die Ursache klären; Prüfungen und
Schutzregeln bleiben aktiv. Rohlogs können Namen, Tokens oder
Workspace-Inhalte enthalten. Zum Teilen die
[pseudonymisierte Diagnose](tools/README.md#pseudonymisierte-diagnose)
nutzen.

```bash
cd /opt/coder
sudo docker compose ps
sudo docker compose logs --tail=50 coder postgres caddy
sudo docker compose config --quiet
```

## A. Setup bricht ab

| Meldung | Prüfen und beheben |
|---|---|
| **A1** Docker-GPG-Fingerprint unerwartet | Download mit `curl -fsSL https://download.docker.com/linux/debian/gpg \| gpg --show-keys --with-fingerprint` prüfen. Der installierte Schlüssel bleibt erhalten. Nur nach Abgleich mit der [Docker-Quelle](https://docs.docker.com/engine/install/debian/) einen neuen Pin übernehmen. |
| **A2** `docker info` antwortet nicht | `systemctl status docker`, `sudo journalctl -u docker -n 50`, freier Platz. Docker erst nach Klärung starten. |
| **A3** `.env` unvollständig oder doppelte Einträge | Beide Passwortschlüssel müssen genau einmal vorkommen. Werte mit einer sicheren Kopie abgleichen und fehlende ergänzen. Bei Totalverlust [Restore Pfad B](RESTORE.md#pfad-b--dump-ohne-env). |
| **A5** Newline/NUL im `.env`-Wert | Datei lokal mit `sudoedit` korrigieren. Schlüsselzeilen wiederherstellen und Secret-Werte nicht ausgeben oder still trimmen. |
| **A6** Fremder Listener | `ss -tlnp`, `ss -ulnp`, `sudo docker ps`. Dienst identifizieren und gezielt umziehen oder stoppen. |
| **A7** SSH-Firewall-Preflight | `sudo sshd -T`, `sudo ufw status numbered`. SSH-Konfiguration bzw. UFW reparieren. Ein anderer SSH-Port als 22 ist erlaubt; es gibt keinen Bypass. |
| **A8** Wenig Platz unter `/opt/coder` | `df -h /opt/coder`, `sudo docker system df`. Logs, Backup-Retention und alte Images prüfen. Benötigte Rollback-Images behalten. |
| **A9** Setup unterbrochen | Letzte Fehlermeldung prüfen, dann Setup wiederholen. Atomar verwaltete Dateien bleiben bei fehlgeschlagener Validierung erhalten. |

### A4. `POSTGRES_PASSWORD` ist nicht hexadezimal

Im Wartungsfenster zuerst ein geprüftes Backup sicherstellen. Neues
Hex-Passwort wählen, z. B. aus `openssl rand -hex 24`. Zuerst die
DB-Rolle ändern: `sudo docker exec -it coder-postgres psql -U coder -d coder`,
dort `\password coder`. Erst nach Erfolg denselben Wert in der
geschützten `.env` eintragen. Im Verzeichnis `/opt/coder` den Coder-Dienst
mit `sudo docker compose up -d --no-deps coder` neu erstellen und den
Login prüfen. Danach Setup erneut ausführen. Grafanas Passwort bleibt
dabei unverändert.

### A10. Docker-Log-Limits fehlen

In `/etc/docker/daemon.json` vorhandene Optionen behalten und
`"log-driver": "json-file"` sowie
`"log-opts": {"max-size": "10m", "max-file": "3"}` ergänzen. Docker im
[Wartungsfenster](OPERATIONS.md#7-wartung) neu starten; das unterbricht
Workspaces.

## B. Zugriff, DNS und TLS

### B1/B6. `/healthz` nicht 200 oder nur lokal erreichbar

Vom Server mit und ohne DNS-Umweg vergleichen:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' --max-time 10 \
  --resolve coder.ghse-unterricht.de:443:127.0.0.1 \
  https://coder.ghse-unterricht.de/healthz
curl -sS -o /dev/null -w '%{http_code}\n' --max-time 10 \
  https://coder.ghse-unterricht.de/healthz
```

Scheitert nur der öffentliche Pfad, DNS, Portweiterleitung, Schul-Proxy
und ACME mit dem Netzwerkadmin prüfen. Geht es von außen, aber nicht aus
dem Schulnetz, Hairpin-NAT und internes DNS prüfen. `docker compose ps`
und Caddy-Logs trennen Stack- von Netzproblemen. TLS-Prüfung beibehalten.

### B2/B3/B5. App-Subdomain oder Zertifikat fehlt

`getent hosts setup-probe-$RANDOM.coder.ghse-unterricht.de` prüft
Wildcard-DNS. Beim ersten App-Aufruf kann Caddy das Zertifikat erst
beantragen. Bei anhaltendem TLS-Fehler Caddy-Logs und
[Ausstellungsbudget](SECURITY.md#3-tls-und-sni) prüfen.

Test im Caddy-Container:

```bash
sudo docker exec coder-caddy wget -qO- -T 3 \
  'http://127.0.0.1:9123/ask?domain=8080--main--ws--user.coder.ghse-unterricht.de'
```

`200` erlaubt das Muster, `404` lehnt es ab. Bei Verbindungsfehler
Container und Caddyfile prüfen. Den `ask`-Filter nicht aufweiten.

### B4. SSH-Zugang fehlt

Über Konsole oder Zweit-Zugang `sudo fail2ban-client status sshd`,
`sudo ufw status numbered` und `sudo journalctl -u ssh -n 50` prüfen.
Eigene IP bei einem bestätigten Ban mit
`sudo fail2ban-client set sshd unbanip <IP>` freigeben. Key-only bei
Fehlkonfiguration nach [SSH-Rückweg](SECURITY.md#1-ssh) zurücknehmen.

### B7. Workspace-Agent, App 502/404 oder leerer Editor

Provisionierung, Agent-Verbindung, App und Browser getrennt prüfen.
Zeitpunkt mit Zeitzone, Agent- und App-Status erfassen. Im Workspace
die konfigurierte Coder-URL per `curl` prüfen. Auf dem Testhost muss
die [Test-Access-URL](AGENTEN.md#31-hetzner-zugang-für-den-agenten)
erreichbar sein. Bei Problemen nur im Schulnetz auch B1/B6 prüfen.

Bleibt der Agent „connecting“ und antworten App-Ports mit 502 oder
Timeout, obwohl der Container läuft: im Container `ip -brief addr`
prüfen. Gibt es nur `lo`, hält Tailscale das Netz für „down“ und baut
keine DERP-Verbindung auf (Agent-Log: `skipped sending node; no
PreferredDERP`). `network_mode = "none"` ist deshalb untauglich; das
interne Bridge-Netz ohne Default-Route liefert die nötige Adresse.
Direkter Zugriff auf `127.0.0.1:<port>` im Container beweist nur, dass
die Anwendung läuft, nicht dass Coder sie erreicht.

Bei `Could not resolve host`: `/etc/resolv.conf` und Auflösung im
betroffenen Container prüfen. `resolvectl status` zeigt die
Schul-Resolver. Diese als `dns` in die vorhandene Docker-Konfiguration
eintragen, Log-Limits und übrige Schlüssel behalten und Docker im
Wartungsfenster neu starten. Erst nach bestandener DNS- und Agent-Probe
die Build-/Container-DNS-Workarounds aus den Templates entfernen.
Öffentliche Resolver können den Schulfilter umgehen.

### B8. Ping und SSH gehen, Web im Schulnetz nicht

`sudo iptables -vnL DOCKER-USER --line-numbers`: Steht `RETURN`
für `RELATED,ESTABLISHED` vor den Drops? Ziel-Drops ohne diese
Ausnahme treffen Antworten an Clients aus `10/8`. Die geprüfte
Fassung von `workspace-egress.sh` über das Setup ausrollen und
erneut aus dem Schulnetz prüfen. Die Drops schützen weiterhin vor
neuen Verbindungen aus Workspaces.

### B9/B10/B11. Weitere Coder-Fehler

| Symptom | Nächster Schritt |
|---|---|
| **B9** `pull access denied for sha256` | Bei parallelem Workspace-Build kann derselbe Tag ersetzt werden. Vorinstallierte Images aus CI verwenden und Registry-Zugriff prüfen ([Template-Repo](https://github.com/MaximilianHertenstein/coder_templates#images)). |
| **B10** `coder stop` findet fremden Workspace nicht | Die Namensauflösung betrifft eigene Workspaces. Für einen freigegebenen Eingriff die Workspace-ID nutzen: Stop-Build an `/api/v2/workspaces/<id>/builds` mit aktueller Template-Version und `transition: stop`; TTL über `/api/v2/workspaces/<id>/ttl`. |
| **B11** Kurz nach Reboot keine Website | Containerstatus und Startzeiten prüfen. Caddy und Postgres brauchen Anlaufzeit. Bleibt nur der Schulnetzpfad betroffen, B8 prüfen. |

### B12. IServ-Refresh: `invalid_grant`

Bei „Could not refresh expired OpenID Connect token“ hat IServ das
Refresh-Token abgelehnt. Erneute Anmeldung über **Mit IServ anmelden**
hat geholfen; kein Workspace-Reset nötig. Ursache offen.

Login- und Fehlerzeitpunkt mit Zeitzone erfassen. Betreiber und
IServ-Admin vergleichen die entsprechenden Log-Ausschnitte auf Ablauf,
Widerruf und konkurrierende Refresh-Aufrufe
([Coder #25275](https://github.com/coder/coder/issues/25275)).
Fehlendes `offline_access` in der Discovery belegt keine Ursache.
Scopes, Laufzeiten und Client erst nach isolierter Prüfung ändern.
Leere Editor-Seiten separat nach B7 untersuchen.

## C. Stack und Anmeldung

| Symptom | Prüfen und beheben |
|---|---|
| **C1/C4** Container fehlt, Postgres nicht `healthy` | `sudo docker compose ps -a`, Postgres-Logs und Docker-Journal prüfen. Nach Behebung `sudo docker compose up -d` und [Betriebschecks](OPERATIONS.md#5-gesundheit-prüfen). |
| **C2** Docker-GID fehlt in `GroupAdd` | `getent group docker` und `sudo docker inspect -f '{{json .HostConfig.GroupAdd}}' coder` abgleichen. Setup schreibt die aktuelle GID. |
| **C3** Caddy-Änderung wirkt nicht | [Caddyfile prüfen und neu laden](OPERATIONS.md#4-start-stop-status). Gewollte Änderung ins Repo übernehmen. |
| **C5** Keine Prometheus-Regeln oder Grafana-Datasource | Regeln unter `/alerts` und Provisioning-Logs prüfen. Prometheus per HUP, Grafana per Neustart neu laden. |

### C6. IServ-Button fehlt, Login scheitert oder Coder startet nicht

Coder-Logs lokal auf OIDC-Fehler prüfen. `stat` auf `oidc.env` und
`docker compose config --quiet` prüfen, ohne Umgebungswerte auszugeben.
Issuer/Discovery `https://ghse.de/.well-known/openid-configuration`,
`OIDC_INTERNAL_HOST`, exakte Callback-URL, Secret und
`email_verified` beim IdP prüfen. Bei gleichem E-Mail-Konto mit
einem separaten Testkonto prüfen; kein E-Mail-Fallback aktivieren.

Startschleife: `OIDC_ENABLED=false` in `oidc.env`, Setup erneut.
Danach lokale Anmeldung prüfen. Weitere Schritte:
[IServ-Konfiguration](OPERATIONS.md#3-iserv-oidc).

## D. Backup

| Meldung | Nächster Schritt |
|---|---|
| **D1** Kein neues Backup | `/var/log/coder-backup.log`, `systemctl is-active cron` und Cron-Datei prüfen. Bei Lock laufenden Auftrag abwarten. Danach ggf. manueller Backup-Lauf. |
| **D2** Gzip- oder SQL-Header-Prüfung rot | Gültigen Vorgänger identifizieren, PostgreSQL-Status und Platte prüfen. Das Skript benennt einen fehlerhaften Dump nicht als fertiges Backup. |
| **D3** Unter 500 MiB frei | `df -h /opt/coder/backups`; Platz schaffen, ohne den letzten gültigen Dump zu verlieren. |
| **D4** Dump auffällig klein | Mit dem Vorgänger und bekannten Änderungen vergleichen; Datenstand per Test-Restore prüfen. |
| **D5** Backup-Metrik fehlt | `node-textfile` (Modus `0755`), `coder_backup.prom`, Mount und node-exporter-Logs prüfen. Ein Metrikfehler macht den Dump nicht ungültig. |

## E. Wartung und Firewall

| Meldung | Nächster Schritt |
|---|---|
| **E1/E3** UFW aus, SSH- oder Webregel fehlt | `sudo ufw status numbered`. Schutzregeln per Setup wiederherstellen, Deny vor SSH-Allow und keinen Grafana-Port prüfen. |
| **E2** Fail2ban oder `sshd`-Jail inaktiv | `sudo fail2ban-client status sshd`, Journal und `10-coder-sshd.local` prüfen; eine vorhandene `jail.local` mit einbeziehen. |
| **E4** Update-Gate rot | Pull, Backup, DB-Inventur und Containerstatus anhand der Meldung prüfen. Downgrade erst nach Prüfung der [Datenbankversion](RESTORE.md#versionen-und-wiederholung). |
| **E5/E6** Reset-Inventur, Volume oder Bestätigung blockiert | Betroffene Container und Volumes inventarisieren. [Reset](OPERATIONS.md#komplett-reset) verlangt Terminal und Backup; `--force` übergeht keine Inventur. |
| **E7** Grafana-Passwort und `.env` nicht mehr synchron | [Rotation](OPERATIONS.md#grafana-passwort-rotieren) ab der fehlgeschlagenen Phase prüfen. Postgres-Passwort nicht ändern. |
| **E8** Docker-Origin könnte automatische Engine-Updates erlauben | `apt-config dump`, `/etc/apt/apt.conf.d/` prüfen. Fremde Origins-Konfiguration nur nach Prüfung ändern. |

## F. Restore

**F1:** Bei Importfehler bleibt Coder gestoppt. Dump, PostgreSQL-Version
und `pipefail` prüfen. **F2:** Falsche Datenprobe: Import und Dump prüfen;
ein HTTP 200 zählt nicht. **F3:** Für falsches Grafana-Passwort die
[Rotation](OPERATIONS.md#grafana-passwort-rotieren) verwenden.
[Vollständiger Ablauf](RESTORE.md).

## G. Erwartete Meldungen

- **G1:** Das Setup setzt verwaltete Dateien zurück. Dauerhafte
  Änderungen ins Repo oder in ein eigenes vorrangiges Drop-in.
- **G2:** Passwort-Login bei SSH ist eine
  [bewusste Vorgabe](SECURITY.md#1-ssh); Root bleibt ohne Passwort-Login.
- **G3:** `IPV6=no` in `/etc/default/ufw` begrenzt die UFW-Regeln auf IPv4.
  Bei einem Dual-Stack-Host beide Pfade prüfen.
