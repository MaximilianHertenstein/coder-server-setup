# TROUBLESHOOTING.md – Fehlerbilder, Diagnose, Behebung

Alle Meldungen und Befehle stammen aus dem tatsächlich vorliegenden
`setup-coder.sh` bzw. den von ihm erzeugten Skripten.
**Erst diagnostizieren, dann ändern.** Kein Problem wird dadurch gelöst,
dass eine Prüfung abgeschaltet, eine Firewall-Regel dauerhaft entfernt
oder eine Verifikation übersprungen wird.

Einstieg: [README.md](README.md) · Betrieb: [OPERATIONS.md](OPERATIONS.md) ·
Sicherheit: [SECURITY.md](SECURITY.md) · Restore: [RESTORE.md](RESTORE.md)

## 0. Immer zuerst

```bash
cd /opt/coder && sudo docker compose ps
sudo docker logs coder --tail=50
sudo docker logs coder-postgres --tail=50
sudo docker logs coder-caddy --tail=50
sudo docker compose -f /opt/coder/docker-compose.yml config --quiet
tail -50 /var/log/coder-backup.log
```

Zusammenfassung des letzten Setup-Laufs steht am Ende dessen Ausgabe
(`[OK]`/`[WARNUNG]`/`[FEHLER]`). Das Setup meldet `FEHLER` nur, wenn es
auch `exit 1` liefert – Warnungen lassen den Stack laufen.

---

## A. Der Setup-Lauf bricht ab

### A1. `Fehler: Docker-GPG-Fingerprint unerwartet (...)`

| | |
|---|---|
| **Diagnose** | `sudo gpg --show-keys --with-colons /etc/apt/keyrings/docker.gpg \| awk -F: '/^fpr:/ {print $10; exit}'` |
| **Erwartete Ursache** | Docker hat den Signaturschlüssel rotiert; der im Skript hinterlegte Fingerprint `9DC8…CD88` stimmt nicht mehr. |
| **Sichere Behebung** | Fingerprint unter <https://docs.docker.com/engine/install/debian/> abgleichen, bei Abweichung den Wert **nach Prüfung** der Quelle im Skript anpassen, Setup erneut ausführen. Nicht das Prüfen entfernen. |

### A2. `Fehler: Docker-Daemon antwortet nicht (docker info)`

| | |
|---|---|
| **Diagnose** | `systemctl status docker --no-pager`, `sudo journalctl -u docker -n 50` |
| **Erwartete Ursache** | Dienst nicht gestartet, defekte Installation, Platte voll. |
| **Sichere Behebung** | `sudo systemctl start docker`; danach Setup erneut. Bei dauerhaftem Scheitern erst die Ursache im Journal klären, nicht das Setup weiterläufig erzwingen. |

### A3. `/opt/coder/.env existiert, ist aber unvollständig`

| | |
|---|---|
| **Diagnose** | `sudo awk -F= '{ if ($1 == "POSTGRES_PASSWORD") name=$1; else if ($1 == "GRAFANA_ADMIN_PASSWORD") name=$1; else next; print name ": " (substr($0, index($0, "=") + 1) != "" ? "vorhanden" : "leer") }' /opt/coder/.env`, `sudo stat -c '%a %U:%G %n' /opt/coder/.env` – zeigt keine Secret-Werte |
| **Erwartete Ursache** | Hand-Edit oder abgebrochener Lauf hat Schlüssel entfernt/geleert. |
| **Sichere Behebung** | Fehlende Schlüssel von Hand ergänzen, vorhandene Werte behalten (Reparaturtext des Setups), danach Setup erneut ausführen. Eine Passwort-Rotation (OPERATIONS §7) setzt nur `GRAFANA_ADMIN_PASSWORD` und vervollständigt keine fehlenden Schlüssel. Bei fehlender `.env` oder Totalverlust: vollständige `.env` wiederherstellen bzw. Restore nach Runbook. |

### A4. `/opt/coder/.env: POSTGRES_PASSWORD ist nicht-hex`

| | |
|---|---|
| **Diagnose** | `sudo awk -F= '$1 == "POSTGRES_PASSWORD" { v = substr($0, index($0, "=") + 1); print "POSTGRES_PASSWORD: " (v ~ /^[0-9a-f]+$/ ? "hex" : "nicht-hex") }' /opt/coder/.env` – zeigt keinen Secret-Wert |
| **Erwartete Ursache** | Legacy-Wert mit Sonderzeichen aus einer älteren Installation. |
| **Sichere Behebung** | Rezept darunter ausführen (Reihenfolge DB → `.env` → Coder), danach Setup erneut. `GRAFANA_ADMIN_PASSWORD` löst diesen Abbruch nicht mehr aus (frei wählbar); drehen nach OPERATIONS §7. |

`POSTGRES_PASSWORD` neu setzen – Reihenfolge DB → `.env` → Coder, damit ein
Abbruch immer den alten, konsistenten Zustand lässt (F-010); ein Tausch in
umgekehrter Reihenfolge trennt Coder von der DB:

```bash
PG=$(openssl rand -hex 24)
printf "ALTER USER coder WITH PASSWORD '%s';\n" "$PG" \
  | sudo docker exec -i coder-postgres psql -v ON_ERROR_STOP=1 -U coder -d coder
sudo sed -i "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${PG}|" /opt/coder/.env
cd /opt/coder && sudo docker compose up -d --no-deps coder
```

Der neue Wert steht kurz in der Prozessliste der eigenen root-Shell (gleiche
Privilegienebene); nirgends in Logs, Tickets oder Chats weitergeben.

### A5. `.env-Wert enthält Newline/NUL – wird nicht still getrimmt`

| | |
|---|---|
| **Diagnose** | `sudo python3 -c 'from pathlib import Path; b=Path("/opt/coder/.env").read_bytes(); print("NUL:", "ja" if b"\0" in b else "nein", "Zeilen:", len(b.splitlines()))'` – die reguläre `.env` hat zwei Schlüsselzeilen (ältere Installationen drei); das Kommando gibt keine Werte aus |
| **Erwartete Ursache** | Zeilenumbruch beim Hand-Edit; grep/compose lesen nur die erste Zeile. |
| **Sichere Behebung** | Die fehlerhafte Zusatzzeile entfernen und die Schlüsselzeilen wiederherstellen, ohne Secret-Werte zu trimmen oder auszugeben. Danach Setup erneut ausführen; zeigt das Setup-Gate `POSTGRES_PASSWORD ist nicht-hex` an: A4. |

### A6. `Port <p>/<pr> von fremdem Listener belegt (B2-008)`

| | |
|---|---|
| **Diagnose** | `ss -tlnp \| grep -E ':(80\|443\|9090\|9100\|3001) '`, `ss -ulnp \| grep 443`, `sudo docker ps --format '{{.Names}} {{.Ports}}'` |
| **Erwartete Ursache** | Ein anderer Dienst (Apache/nginx, alter Stack, Fremd-Container) hält einen der geprüften Ports. Eigene `coder`-Container werden unterdrückt – eine Meldung betrifft also wirklich jemand anderen. |
| **Sichere Behebung** | Fremden Dienst identifizieren und bewusst stoppen/umziehen (`sudo systemctl status <dienst>`), **bevor** `up -d` läuft. Die Warnung nicht ignorieren: Caddy startet sonst nicht sauber. |

### A7. Abbruch: SSH-Firewall-Preflight

| | |
|---|---|
| **Diagnose** | `sudo sshd -T \| grep '^port '`, `sudo ufw status numbered` |
| **Erwartete Ursache** | `sshd -T` ist fehlgeschlagen oder liefert keinen Port (dann bricht das Setup vor jeder Serveränderung ab); oder `ufw status` ist nicht lesbar. |
| **Sichere Behebung** | Das Setup hat vor jeder Firewall-Änderung abgebrochen. Ist sshd nicht lesbar/fehlt der Port: `openssh-server` installieren bzw. die Konfiguration reparieren, dann erneut ausführen. Von 22 abweichende Ports (z. B. `2222`) sind kein Abbruchgrund mehr – ufw-Regel und fail2ban-Port folgen der Erkennung; für die sshd_config-Seite selbst gilt: Port-Änderungen in `/etc/ssh/sshd_config.d/` eintragen (vorgezogene Drop-In-Datei), nicht in der Hauptdatei. Quellregeln und fremde ufw-Regeln werden nie angefasst; wer sie ändern will, tut das manuell (`sudo ufw status numbered`, `sudo ufw delete …`) – es gibt keinen Bypass-Parameter mehr. |

### A8. `Wenig Platte unter /opt/coder (< 1 GB)`

| | |
|---|---|
| **Diagnose** | `df -h /opt/coder`, `sudo docker system df`, `ls -lh /opt/coder/backups \| tail` |
| **Erwartete Ursache** | Images, Backups, Container-Logs. |
| **Sichere Behebung** | Alte Backups außerhalb der letzten 14 prüfen, alte Images manuell (`sudo docker image prune`, **nach** Prüfung, dass kein Rollback nötig ist), Logs bereinigen. Kein Auto-Prune im Update – alte Images sind die Rollback-Basis. |

### A9. Setup bricht mitten im Lauf ab (SSH-Abbruch, Reboot)

| | |
|---|---|
| **Diagnose** | Letzte Ausgabe lesen; das Setup nennt die fehlgeschlagene Prüfung/Datei. Jede Datei wird atomar geschrieben (Temp validieren, dann `mv`) – eine abgebrochene Validierung lässt die Live-Datei unangetastet. |
| **Erwartete Ursache** | SSH-Abbruch, Reboot oder ein Preflight-/Validierungsfehler mitten im Lauf. |
| **Sichere Behebung** | Setup erneut ausführen (idempotent, setzt am nächsten fehlenden Punkt ein). Bei einer abgebrochenen Passwort-Rotation (Grafana schon neu, `.env` noch alt): OPERATIONS §7 nochmals durchlaufen. Kein Secret als Befehlsargument, Ticket- oder Logtext weitergeben. |

### A10. `Fehler: /etc/docker/daemon.json existiert, enthält aber kein Log-Limit (max-size/max-file)`

| | |
|---|---|
| **Diagnose** | `sudo cat /etc/docker/daemon.json`; `sudo docker info --format '{{.LoggingDriver}}'` |
| **Erwartete Ursache** | Vorhandene Docker-Konfiguration (z. B. von einem anderen Setup-Skript) ohne Log-Opts. Das Setup schreibt fremde Konfigurationen bewusst weder um noch mergt sie (kein jq als Abhängigkeit) – das wäre ein stiller Verlust von `insecure-registries`, `live-restore` o. Ä. |
| **Sichere Behebung** | Die beiden Schlüssel von Hand ergänzen, übrige Einträge behalten, dann `sudo systemctl restart docker` und Setup erneut ausführen: `{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }`. Die Datei **nicht** löschen, solange dort weitere Optionen stehen. |

---

## B. Zugriff, DNS, TLS

### B1. `https://…/healthz` liefert nicht 200

| | |
|---|---|
| **Diagnose** | `curl -s -o /dev/null -w '%{http_code}\n' --max-time 10 https://coder.ghse-unterricht.de/healthz`; `getent hosts coder.ghse-unterricht.de`; `sudo docker logs coder-caddy --tail=50`; `sudo docker compose ps` |
| **Erwartete Ursache** | (1) DNS fehlt → Code `000` und `getent` ohne Ergebnis; (2) Portweiterleitung 80/443 fehlt; (3) Zertifikat noch nicht ausgestellt (On-Demand-Erstverzögerung 5–30 s); (4) Coder-Container down; (5) der Schul-Proxy antwortet selbst oder reicht ACME/HTTPS nicht durch. |
| **Sichere Behebung** | Ursache 1/2: DNS-Eintrag und Weiterleitung im Schulnetz einrichten, dann Setup erneut ausführen (Kopfprinzip: Stack läuft trotzdem). Ursache 3: `sudo docker logs coder-caddy --since 10m` beobachten, kurz erneut abfragen. Ursache 4: siehe Abschnitt C. Ursache 5: am Server direkt prüfen (`curl -H 'Host: coder.ghse-unterricht.de' http://127.0.0.1/healthz` → 308, `curl --resolve coder.ghse-unterricht.de:443:127.0.0.1 https://coder.ghse-unterricht.de/healthz` → 200); kommt von außen etwas anderes, Netzwerkadmin mit dem Caddy-Log aus dem Challenge-Pfad informieren. **Nicht** TLS-Prüfungen abschalten oder auf `http://` umstellen. |

### B2. `Wildcard-DNS fehlt (*.… löst nicht auf)`

| | |
|---|---|
| **Diagnose** | `getent hosts setup-probe-$RANDOM.coder.ghse-unterricht.de` |
| **Erwartete Ursache** | Es existiert nur der A-Eintrag für die Apex-Domain, kein Wildcard-Eintrag. |
| **Sichere Behebung** | Wildcard-A-Eintrag `*.coder.…` → öffentliche IP setzen, dann Setup erneut. Ohne ihn laufen Workspace-Apps/Port-Forwarding nicht (Apex-OK gilt nicht für Apps). |

### B3. Workspace-App-URL braucht 5–30 s beim ersten Aufruf / TLS-Fehler

| | |
|---|---|
| **Diagnose** | `sudo docker logs coder-caddy --since 1h \| grep -iE 'obtaining\|error\|acme'`; Zählung jüngerer Zertifikate: `sudo docker exec coder-caddy sh -c "find /data/caddy/certificates -name '*.crt' -mtime -7" \| wc -l` |
| **Erwartete Ursache** | On-Demand-TLS: Zertifikat wird erst bei Bedarf ausgestellt. Bei Erschöpfung des Wochenbudgets (50/Domain, geteilt) schlägt die Ausstellung fehl. |
| **Sichere Behebung** | Abwarten und erneut prüfen; bei Budget-Verdacht die Zählung oben gegen die 50er-Grenze der Domain halten (keine automatische Überwachung). Budget-DoS-Muster: viele junge Zertifikatsdateien + TLS-Fehler im Unterricht → D-TLS-Eigentümer melden, DNS-01 als Fallback. **Nicht** `ask` entfernen (damit bricht die On-Demand-Ausstellung komplett) und kein zweites Zertifikat-Setup parallel aufsetzen. |

### B4. SSH-Login schlägt fehl / ich sitze draußen

| | |
|---|---|
| **Diagnose** | `sudo fail2ban-client status sshd` (eigene IP gebannt?), `sudo ufw status numbered`, `sudo journalctl -u ssh -n 50` |
| **Erwartete Ursache** | fail2ban-Ban nach 5 Fehlversuchen (1 h), ufw-Regel geändert, oder nach dem SSH-Härtungs-Drop-In (SECURITY Abschnitt 1) ohne funktionierenden Key. |
| **Sichere Behebung** | Über Zweit-Zugang (Konsole/Proxmox/iDRAC): `sudo fail2ban-client set sshd unbanip <ip>`. Ohne funktionierenden Key-Zugang das Härtungs-Drop-In entfernen: Rollback wie in [SECURITY.md](SECURITY.md) Abschnitt 1 (`rm` + `sshd -t` + `reload`). Das Drop-In nur nach getestetem Key-Login und Zweit-Zugang anlegen. |

### B5. Workspace-Subdomain bekommt kein Zertifikat (ask meldet 404 / Connection refused)

| | |
|---|---|
| **Diagnose** | `docker exec coder-caddy wget -qO- -T 3 'http://127.0.0.1:9123/ask?domain=<NAME>'` (200 = erlaubt, 404 = verboten); `docker exec coder-caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile`; `docker logs coder-caddy --tail=50`; `sudo docker compose -f /opt/coder/docker-compose.yml config \| grep -A3 on_demand` |
| **Erwartete Ursache** | (1) Der Name passt nicht zum Coder-Muster (mindestens zwei `--`-Trenner, keine Punkte in der ersten Gruppe) – dann ist 404 **korrekt**; das Subformat steht in `SECURITY.md` Abschnitt 3. (2) `Connection refused` = Endpunkt nicht erreichbar, weil Caddyfile/Container-Status defekt ist. (3) Caddyfile-Syntaxfehler. |
| **Sichere Behebung** | Bei (1): Subdomain-Format prüfen, nicht das Muster aufweiten (`.*` würde jede Zertifikatsausstellung öffnen). Bei (2)/(3): Caddyfile aus `setup-coder.sh` neu schreiben (Setup erneut ausführen), danach den Befehl oben wiederholen. **Nicht** `on_demand` entfernen – dann scheitert die Wildcard-Ausstellung komplett. |

### B6. Lokal geht es (mit `--resolve`), von außen/öffentlicher Pfad nicht

Seit 2026-11-22 liefert der öffentliche Pfad 200 (Zertifikat ausgestellt).
B6 betrifft nur noch Tests **aus dem Schulnetz**, wenn Hairpin-NAT fehlt,
oder den Workspace-Agenten (dann B7).

| | |
|---|---|
| **Diagnose** | Beide Pfade wie in Schritt 7 getrennt testen: lokal `curl -sS --max-time 10 -o /dev/null -w '%{http_code}\n' --resolve coder.…:443:127.0.0.1 https://coder.…/healthz`, öffentlich ohne `--resolve` (echter DNS-Weg), zusätzlich von einem externen Netz (Handy-Hotspot) derselben URL. `getent hosts coder.…` zeigt die öffentliche IP. |
| **Erwartete Ursache** | NAT-Hairpin/Loopback: der Router im Schulnetz erlaubt es LAN-Clients nicht, die eigene öffentliche IP anzusprechen (Verbindung hängt/`000`), während der lokale `--resolve`-Pfad und echte externe Clients einwandfrei laufen. |
| **Sichere Behebung** | Ergebnis außerhalb des Schulnetzes verifizieren (Hotspot/externes Netz): dort 200 = Betrieb in Ordnung, Hairpin ist nur ein Testeffekt. Hairpin-NAT am Router aktivieren, falls vorhanden und gewünscht; sonst LAN-Tests über den lokalen Pfad dokumentieren und den öffentlichen Pfad nur extern prüfen. **Nicht** Caddy/TLS umkonfigurieren – die Ursache liegt am NAT, nicht am Stack. |

### B7. Workspace baut, aber der Agent verbindet nicht (`coder ssh` hängt, App 502/404)

| | |
|---|---|
| **Diagnose** | `coder list` (Status), in der UI „Agent not connected“; `sudo docker logs coder --tail=50 \| grep -i agent`; im Workspace-Container `env \| grep CODER_AGENT_URL` (nur solange er läuft). |
| **Erwartete Ursache** | Der Workspace-Agent verbindet sich zur `CODER_ACCESS_URL`. Ist die aus dem Workspace nicht erreichbar, baut der Workspace trotzdem, aber der Agent bleibt getrennt. Typisch: der Testhost zeigt auf die Produktionsdomain, Hairpin-NAT fehlt, oder die Domain zeigt nach einem Umzug auf den falschen Server. |
| **Sichere Behebung** | Produktion: im Workspace prüfen, ob die Domain erreichbar ist (`curl -s -o /dev/null -w '%{http_code}\n' https://coder.ghse-unterricht.de/healthz`); wenn nicht, im Template einen Host-Eintrag `coder.ghse-unterricht.de` → `10.16.1.13` setzen (Docker-Provider `hosts`). Testhost: `CODER_ACCESS_URL=http://172.17.0.1:3000` und `ports: 172.17.0.1:3000:3000`, coderd neu starten, Workspace neu bauen (Test-Override, wird vom Setup überschrieben). **Nicht** den Agent im Template abschalten. |

**Docker-DNS als Ursache (Schulserver, 2026-11-22):** Bricht der Image-Build
mit `curl: (6) Could not resolve host` ab, oder können Startskripte und Agent
externe Namen nicht auflösen, erbt der Container die Resolver-Adresse aus
systemd-resolved (`127.0.0.53`). Prüfen:

```bash
docker exec coder-caddy cat /etc/resolv.conf     # zeigt 127.0.0.53?
docker exec coder-caddy nslookup github.com      # scheitert?
resolvectl status | grep -A3 'DNS Servers'       # echte Schul-Resolver
```

Dauerhaft: die Schul-Resolver in `/etc/docker/daemon.json` eintragen,
Docker neu starten (kurze Unterbrechung, Wartungsfenster), danach die
Template-Workarounds entfernen:

```json
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "dns": ["<Schul-Resolver-1>", "<Schul-Resolver-2>"]
}
```

Öffentliche Resolver (`1.1.1.1`, `8.8.8.8`) nur, wenn die Schule keine
DNS-Filterung betreibt – sonst umgehen die Workspaces den Filter. Bis zum
Fix nutzen die neun Templates `network_mode = "host"` beim Build und
explizite `dns` im Container; beides gehört nach dem Fix wieder raus.
Details stehen im `coder_templates`-README.

### B8. Aus dem Schulnetz: Ping und SSH gehen, Port 80/443 nicht (`DOCKER-USER`)

| | |
|---|---|
| **Symptom** | Schul-PC (`10.x`) erreicht `10.16.1.13` per Ping und SSH, aber `Test-NetConnection 10.16.1.13 -Port 443` (und `-Port 80`) scheitert; `curl --resolve coder.…:443:10.16.1.13` läuft in ein Timeout. Von außen liefert Port 80 `503 No server is available to handle this request.` mit `Via: … (squid/5.7)`; HTTPS bricht nach dem ClientHello ohne ServerHello ab. |
| **Diagnose** | Auf dem Server: `sudo iptables -S DOCKER-USER` – die **erste** Regel muss `-m conntrack --ctstate RELATED,ESTABLISHED -j RETURN` sein. Mitschnitt während eines Client-Tests: `sudo timeout 30 tcpdump -ni any '(tcp port 80 or tcp port 443) and not host 127.0.0.1' -c 40`. Kommt ein SYN an, antwortet der Container auf `veth…`/`br-…`, fehlt das SYN-ACK aber auf `ens18`, und steigt der Zähler von `-d 10.0.0.0/8 -j DROP`, ist es diese Regel. |
| **Erwartete Ursache** | Die Egress-Sperre matcht nur das Ziel. Sie verwarf damit auch die Rückpakete publizierter Ports an alle Clients in `10.0.0.0/8` – und das ist das komplette Schulnetz inklusive des IServ-Proxys (`iserv.ghse.de` = `10.0.0.1`). Ping (INPUT) und SSH (Host-Dienst, INPUT) bleiben erreichbar; nur die DNAT-Wege über `FORWARD` brechen. Weil der Proxy dieselbe Quelle hat, meldet er das Backend als „down". |
| **Sichere Behebung** | `scripts/workspace-egress.sh` neu ausrollen: `cd /root/coder-server-setup && git pull --ff-only && sudo ./setup-coder.sh` (schreibt das Skript nach `/opt/coder/` und startet `coder-egress-firewall.service` neu). Die Kette muss `RETURN (RELATED,ESTABLISHED)` **vor** den beiden `DROP`s enthalten. **Nicht** die DROP-Regeln entfernen – sie sind die Workspace-Egress-Sperre; neue Verbindungen aus Containern nach `10/8` müssen weiter scheitern. Danach vom Schul-PC `Test-NetConnection 10.16.1.13 -Port 443` und `curl -k https://10.16.1.13/healthz` prüfen und den öffentlichen Pfad erneut testen. Im Fall vom 2026-11-24 verschwanden `503` **und** der TLS-Abbruch auf `.109:443` gemeinsam mit dem Fix: Squid schließt die TLS-Verbindung, solange es das Backend nicht erreicht. Bleibt 443 extern tot, während 80 antwortet, erst dann Squid/`https_port` bzw. die Portweiterleitung prüfen. |

---

### B9. Workspace-Start scheitert: `pull access denied for sha256`

| | |
|---|---|
| **Symptom** | Ein Workspace bleibt `failed`. Im Build-Log steht `Unable to create container with image sha256:…: pull access denied for sha256, repository does not exist or may require 'docker login'`. |
| **Erwartete Ursache** | Das Template baut sein Image beim Workspace-Start mit einem gemeinsamen Tag. Bei vielen parallelen Starts überschreiben sich die Builds; der Container greift auf eine Image-ID zu, die ein anderer Lauf gerade ersetzt hat. Am 27.11.2026 zweimal passiert, bei 16 gleichzeitigen SQL-Starts. |
| **Sichere Behebung** | Im Template-Repo das Image in der CI bauen und nach GHCR pushen, im Template nur noch referenzieren (`sql/VERSION`, kein `build` im `docker_image`), dann `coder templates push`. Der Workspace-Start zieht das Image einmal und baut nichts mehr. Am Server ist dafür nichts zu ändern. Das GHCR-Paket muss public sein oder der Docker-Daemon braucht einen Pull-Token. |

---

### B10. `coder stop` auf einem fremden Workspace: `Resource not found`

| | |
|---|---|
| **Symptom** | `coder stop <name>` oder `coder schedule stop <name>` bricht mit `error: Resource not found or you do not have access to this resource` ab, obwohl der Workspace existiert und das Konto Owner ist. |
| **Ursache** | Die CLI löst den Workspace-Namen nur gegen die eigenen Workspaces auf. Für `stop` und `schedule stop` gibt es kein `--owner`. |
| **Lösung** | Über die API mit der Workspace-ID (aus `coder list --all -o json`, Feld `id`): Stop-Build `POST /api/v2/workspaces/<id>/builds` mit `{"transition":"stop","template_version_id":"<aktuelle Version>"}`, Autostop `PUT /api/v2/workspaces/<id>/ttl` mit `{"ttl_ms":1800000}`. `tools/update-workspaces.sh` nutzt denselben Weg für Template-Versionen. Am 29.11.2026 so zwei fremde Workspaces gestoppt. |

---

### B11. Nach einem Reboot ist die Website kurz nicht erreichbar

| | |
|---|---|
| **Symptom** | Direkt nach einem Reboot antwortet `https://…` nicht, oft mit `OpenSSL … unexpected eof` oder `premature end of file`. Nach ein bis zwei Minuten läuft alles. |
| **Erwartete Ursache** | Docker startet Postgres, Coder und Caddy nacheinander. Caddy ist erst erreichbar, wenn sein Container oben ist; das ist Bootzeit, kein Fehler. |
| **Prüfung** | `uptime -s` gegen `docker inspect coder-caddy --format '{{.State.StartedAt}}'` und `docker inspect coder --format '{{.State.StartedAt}}'`. Liegen die Zeiten nah beieinander, war es die Bootzeit. Im Dashboard zeigt die Kachel „Uptime" den Rücksprung auf 0. |
| **Abgrenzung** | Ist die Seite **nur im Schulnetz** tot und von außen erreichbar, fehlt die `RETURN`-Regel in `DOCKER-USER` ([B8](#b8-aus-dem-schulnetz-ping-und-ssh-gehen-port-80443-nicht-docker-user)). Prüfen: `sudo iptables -S DOCKER-USER`, `systemctl status coder-egress-firewall`. |

### B12. Nach ein bis zwei Stunden: „Could not refresh expired OpenID Connect token"

| | |
|---|---|
| **Symptom** | Statt der Workspace-App erscheint ein JSON: `{"message":"Could not refresh expired OpenID Connect token. Try re-authenticating to resolve this issue.","detail":"oauth2: \"invalid_grant\" \"Invalid refresh token\""}`. Nach erneuter Anmeldung über IServ läuft alles weiter. |
| **Erwartete Ursache** | Coder kann das abgelaufene IServ-Token nicht erneuern. Die Discovery von IServ (`https://ghse.de/.well-known/openid-configuration`, geprüft 2026-12-01) führt kein `offline_access`; das Refresh-Token hängt damit an der IServ-Sitzung und läuft mit ihr ab. Es trifft alle Templates gleich, unabhängig vom Fach – welche Stunde es erwischt, hängt nur daran, wann die Sitzungen entstanden sind. |
| **Prüfung** | `sudo docker logs coder --since 3h 2>&1 \| grep -i 'renew OIDC' \| tail -20` zeigt `failed to renew OIDC token`. Den Zeitpunkt mit dem Login des betroffenen Nutzers vergleichen. |
| **Sichere Behebung** | Neu anmelden (Coder → „Mit IServ anmelden"). Kein Servereingriff, keine Daten betroffen. |
| **Nicht tun** | `offline_access` in `CODER_OIDC_SCOPES` aufnehmen: IServ listet den Scope nicht, die Anmeldung würde mit `invalid_scope` abbrechen. Das Setup lehnt andere Scopes deshalb bewusst ab. |

---

## C. Stack und Container

### C1. Ein Container läuft nicht / `[FEHLER] … läuft NICHT`

| | |
|---|---|
| **Diagnose** | `sudo docker ps -a`, `sudo docker logs <name> --tail=100`, `sudo docker inspect -f '{{.State.Health.Status}}' coder-postgres` |
| **Erwartete Ursache** | Postgres nicht healthy → Coder startet nicht (Bedingung `service_healthy`); nach Reboot starten alle parallel und Coder kann gegen unbereites Postgres crash-loopen. |
| **Sichere Behebung** | `cd /opt/coder && sudo docker compose up -d` (winkelt den Stack an), bei Postgres `sudo docker logs coder-postgres` lesen. Nach Reboot den Wiederanlauf prüfen: `sudo docker ps`, Postgres `healthy`, `/healthz` 200. |

### C2. `[FEHLER] Coder-Container GroupAdd enthält docker-GID … NICHT`

| | |
|---|---|
| **Diagnose** | `getent group docker`, `sudo docker inspect -f '{{json .HostConfig.GroupAdd}}' coder` |
| **Erwartete Ursache** | docker-GID hat sich geändert (Neuinstallation/Docker-Update), Compose-Datei und Container sind nicht mehr synchron → kein Socket-Zugriff, keine Workspace-Provisionierung. |
| **Sichere Behebung** | Setup erneut ausführen: es trägt die aktuelle GID fest in die Compose-Datei ein und stellt den Coder-Container bei Änderung neu auf. Danach muss die Probe `[OK] … Socket-Zugriff konfiguriert` lauten. |

### C3. Caddy-Änderung wirkt nicht

| | |
|---|---|
| **Diagnose** | `sudo sha256sum /opt/coder/caddy/Caddyfile`, `sudo docker ps --filter name=coder-caddy` |
| **Erwartete Ursache** | Compose merkt sich Änderungen an eingebundenen Dateien nicht; das Setup lädt die Konfiguration nur bei geändertem Inhalt per `reload` neu (validiert wurde bereits beim Schreiben; kein `restart`: der bräche bestehende Verbindungen). |
| **Sichere Behebung** | Zuerst validieren, dann laden: `docker exec coder-caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile` und danach dasselbe mit `caddy reload`. Schlägt `validate` fehl, behält Caddy die alte Konfiguration – dann erst den Fehler suchen. Besser: Änderung in `setup-coder.sh` vornehmen und das Setup erneut ausführen – sonst setzt der Folgelauf die Datei überschreibend zurück (Abschnitt G). |

### C4. Nach Reboot: Container fehlen oder Postgres nicht `healthy`

| | |
|---|---|
| **Diagnose** | `sudo docker ps -a`, `sudo docker inspect -f '{{.State.Health.Status}}' coder-postgres`, `sudo docker logs coder-postgres --tail=50`, `sudo journalctl -u docker -n 50 --no-pager` |
| **Erwartete Ursache** | Docker startet nach dem Netzwerk; Postgres braucht bis `healthy`, Coder hält sich an `depends_on: service_healthy`, `/healthz` braucht bei On-Demand-Erstausstellung ggf. Minuten. |
| **Sichere Behebung** | Wie C1 (`docker compose up -d` winkelt den Stack an), danach `docker ps` und `/healthz` prüfen. |

### C5. Prometheus zeigt 0 Alarmregeln / Grafana ohne Datasource

| | |
|---|---|
| **Diagnose** | `curl -s http://127.0.0.1:9090/api/v1/rules \| grep -c '"name"'` (erwartet > 0); `docker logs coder-grafana --tail=50 \| grep -i provision`; `ls -l /opt/coder/prometheus/rules/ /opt/coder/grafana/provisioning/datasources/` |
| **Erwartete Ursache** | Prometheus hat SIGHUP nicht verarbeitet oder Grafana hat die geänderte Provisioning-Datei noch nicht eingelesen. |
| **Sichere Behebung** | Prometheus-Konfiguration prüfen und bei Bedarf `sudo docker kill -s HUP coder-prometheus`; Grafana mit `sudo docker restart coder-grafana` neu einlesen lassen. Danach die Diagnose wiederholen. Nicht die `rule_files`-Zeile oder die Provisioning-Mounts entfernen. |

---

### C6. IServ-OIDC: Coder startet nicht, Button fehlt oder Login scheitert

| | |
|---|---|
| **Symptom** | Nach `OIDC_ENABLED=true`/gesetzten Zugangsdaten: `coder` bleibt `restarting`; oder auf `/login` fehlt „Mit IServ anmelden“; oder nach dem IServ-Login kommt „Email not verified“, „Failed exchanging Oauth code“, „Account already linked“ bzw. ein 500er. |
| **Diagnose** | `sudo docker inspect -f '{{.State.Status}}' coder`; `sudo docker logs coder --tail=100 2>&1 \| grep -iE 'oidc\|oauth'`; **ohne Werte** prüfen: `sudo docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' coder \| grep -c '^CODER_OIDC_CLIENT_ID=.'`; `sudo stat -c '%U:%G %a %n' /opt/coder/oidc.env`; Discovery: `curl -sS https://ghse.de/.well-known/openid-configuration \| grep -E '"issuer"\|token_endpoint_auth_methods_supported\|code_challenge_methods_supported'`; Compose: `cd /opt/coder && sudo docker compose config --quiet`. |
| **Erwartete Ursachen** | (a) Client-ID/Secret fehlen, nur eine Angabe gesetzt oder `OIDC_ENABLED=true` ohne beide; (b) Issuer nicht erreichbar/abweichend (Trailing Slash, falsches Schema) – Coder bricht schon beim Start ab; (c) Redirect-URI bei IServ weicht von `https://coder.ghse-unterricht.de/api/v2/users/oidc/callback` ab; (d) Secret falsch oder am Token-Endpoint nicht akzeptiert; (e) IServ liefert `email_verified=false`/kein Claim; (f) E-Mail/Benutzername kollidiert mit einem bestehenden lokalen Konto; (g) Container wurde nach der Änderung nicht neu erstellt, oder der IServ-Client wurde neu angelegt (pairwise `sub` geändert); (h) im Schulnetz löst `ghse.de` auf `10.0.0.1` auf, und die Egress-Sperre verwirft die NEW-Verbindung des `coder`-Containers – Coder bleibt in der Startschleife, obwohl Client-ID/Secret stimmen. |
| **Sichere Behebung** | Bei Startschleife zuerst lokal retten: in `/opt/coder/oidc.env` `OIDC_ENABLED=false` setzen, `sudo ./setup-coder.sh`; Coder startet ohne OIDC, lokale Anmeldung funktioniert. Danach Datei korrigieren und erneut aktivieren. Redirect-URI bei IServ exakt prüfen; Secret über `sudoedit` neu setzen; Setup erneut (Compose-Hash ändert sich, Coder wird neu erstellt). `email_verified` **nicht** mit `CODER_OIDC_IGNORE_EMAIL_VERIFIED=true` umgehen – IServ-Claim korrigieren. Bei Kontokonflikt ein anderes Testkonto verwenden oder das bestehende Konto bewusst umstellen; kein `CODER_OIDC_EMAIL_FALLBACK`. `client_secret_post` ist unterstützt: Der Go-OAuth2-Client probiert zuerst Basic, fällt bei Ablehnung auf POST-Parameter zurück (ein zusätzlicher abgelehnter Request, danach gecacht); PKCE S256 wird automatisch genutzt. Bei (h): `getent hosts ghse.de` und `sudo docker exec coder-caddy nslookup ghse.de` prüfen; `OIDC_INTERNAL_HOST=10.0.0.1` in `oidc.env` setzen, Setup erneut. Die Regel lautet dann `-s <Compose-Subnetz> -d 10.0.0.1/32 -p tcp --dport 443 -j RETURN` und steht vor den DROPs; Workspace-Netze bleiben gesperrt. |

---

## D. Backup

### D1. Kein neues Backup in `/opt/coder/backups`

| | |
|---|---|
| **Diagnose** | `tail -50 /var/log/coder-backup.log`; `systemctl is-active cron`; `cat /etc/cron.d/coder-backup`; `sudo /opt/coder/backup.sh` (manueller Lauf mit Meldung) |
| **Erwartete Ursache** | Cron-Daemon aus (`[FEHLER] Cron-Daemon läuft NICHT`), Lock belegt („übersprungen, Vorgänger läuft noch"), zu wenig Platz, `pg_dump` fehlgeschlagen. |
| **Sichere Behebung** | `sudo systemctl enable --now cron`. Bei Lock: Vorgänger abwarten (Meldetext nennt das Alter des letzten gültigen Backups). Sonst die konkrete Fehlerzeile aus dem Log bearbeiten. **Nicht** das Skript durch häufiges manuelles Ausführen überlagern und **nicht** den Cron-Eintrag löschen. |

### D2. `gzip-Integritätstest fehlgeschlagen` / `kein SQL-Dump-Header`

| | |
|---|---|
| **Diagnose** | `gzip -t <datei>`; `zcat <datei> \| head -c 200` |
| **Erwartete Ursache** | Abbruch mitten im Stream, leeres Stdin, pg_dump-Fehlertext statt Dump. |
| **Sichere Behebung** | Prüfen, ob `coder-postgres` gesund (`pg_isready`), manuellen Lauf wiederholen. Das Skript erzeugt in diesem Fall **keine** Finaldatei – ein defektes Backup wird nie als gültig abgelegt. Das defekte File ggf. entfernen, nachdem das letzte gültige identifiziert ist. |

### D3. `zu wenig freier Platz … Abbruch ohne Datei`

| | |
|---|---|
| **Diagnose** | `df -h /opt/coder/backups`, `ls -lt /opt/coder/backups \| head` |
| **Erwartete Ursache** | Unter 500 MB frei. |
| **Sichere Behebung** | Platz schaffen (alte Logs/Backups außerhalb der letzten 14, alte Images). Der Bodenwert ist bewusst konservativ, aber **unvermessen** – er ersetzt kein Platten-Monitoring. |

### D4. Backup-Datei deutlich kleiner als der Vorgänger (Warnung)

| | |
|---|---|
| **Diagnose** | `ls -l /opt/coder/backups`; Inhaltsvergleich mit dem Vorgänger (`sudo docker exec coder-postgres psql -U coder -d coder -c '\dt'`), Zeitpunkt von Resets prüfen |
| **Erwartete Ursache** | Entweder legitime Verkleinerung (Reset, gelöschte Daten) oder Teilverlust. |
| **Sichere Behebung** | Ursache klären, bevor die Warnung akzeptiert wird. Das Kriterium ist absichtlich nur eine Warnung – eine frische/verkleinerte DB darf nicht abbrechen. |

### D5. Backup läuft, aber `coder_backup_last_success_timestamp_seconds` fehlt

| | |
|---|---|
| **Diagnose** | `ls -ld /opt/coder/node-textfile`; `cat /opt/coder/node-textfile/coder_backup.prom`; `docker exec coder-node-exporter ls -l /var/lib/node-exporter/textfile`; `docker logs coder-node-exporter --tail=20`; `grep -i 'Metrik' /var/log/coder-backup.log` |
| **Erwartete Ursache** | Verzeichnis fehlt oder ist enger als `0755` (backup.sh läuft mit `umask 077`), der textfile-collector ist nicht aktiv, oder nach dem Verzeichnis-Lauf wurde node-exporter nicht neu gestartet. |
| **Sichere Behebung** | `sudo install -d -m 0755 /opt/coder/node-textfile`, `sudo /opt/coder/backup.sh` erneut, `sudo docker restart coder-node-exporter` falls nötig. Wichtig: ein fehlgeschlagener Metrik-Schreibversuch macht ein **gutes Backup nicht** zu einem Fehler – die Dump-Datei bleibt gültig, betroffen ist allein die Alarmregel `BackupStale`. |

---

## E. Firewall, Updates, Wartung

### E1. `[FEHLER] ufw ist NICHT aktiv` / `SSH-ALLOW-Regel fehlt`

| | |
|---|---|
| **Diagnose** | `sudo ufw status verbose`, `grep IPV6 /etc/default/ufw` |
| **Erwartete Ursache** | Lauf abgebrochen vor Schritt 4, oder Regeln wurden manuell verändert. |
| **Sichere Behebung** | Setup erneut ausführen (Regeln werden idempotent gesetzt). Die SSH-Regel ist `ufw allow <sshd-Port>/tcp` (kein `limit` – es würde die geteilte Schul-NAT drosseln); eine alte `limit 22/tcp`-Regel eigener Läufe entfernt das Setup automatisch. Vorgefundene Quellregeln bleiben unangetastet (siehe A7 und [SECURITY.md](SECURITY.md)). |

### E2. `[FEHLER] fail2ban läuft NICHT` / `Jail 'sshd' ist nicht aktiv`

| | |
|---|---|
| **Diagnose** | `sudo systemctl status fail2ban --no-pager`, `sudo fail2ban-client status`, `sudo journalctl -u fail2ban -n 50` |
| **Erwartete Ursache** | Dienst nicht gestartet, Drop-In defekt, `sshd -T` liefert keine `PasswordAuthentication`-Zeile (Drop-In-Problem). Achtung Lese-Reihenfolge: eine vorhandene `/etc/fail2ban/jail.local` hat **Vorrang** vor dem Setup-Drop-In. |
| **Sichere Behebung** | `sudo systemctl restart fail2ban`, danach `sudo fail2ban-client status sshd` muss wieder grün sein. Bei Config-Fehlern `/etc/fail2ban/jail.d/10-coder-sshd.local` und eine vorhandene `jail.local` gegeneinander prüfen (Abschnitt „Vom Setup erzeugte Dateien" in [OPERATIONS.md](OPERATIONS.md)) und das Journal lesen. **Nicht** fail2ban deaktivieren, um die Meldung loszuwerden. |

### E3. `[FEHLER] … 80/tcp fehlt in ufw` u. ä.

| | |
|---|---|
| **Diagnose** | `sudo ufw status numbered` |
| **Erwartete Ursache** | Regeln gelöscht/verändert. |
| **Sichere Behebung** | Setup erneut ausführen. Danach `sudo ufw status` muss `Status: active` und die Regeln (22/tcp ALLOW, 80, 443/tcp, 443/udp; **keine** 3001-Regel – Grafana nur an 127.0.0.1) zeigen. |

### E4. Update läuft nicht durch / `Update-Gate rot`

| | |
|---|---|
| **Diagnose** | Ausgabe des Setup-Laufs (Pre-Upgrade-Backup, `pull`, `up -d`); `sudo docker ps`; `sudo docker inspect -f '{{.State.Health.Status}}' coder-postgres`; `sudo docker logs coder-caddy --tail=50` |
| **Erwartete Ursache** | Pull fehlgeschlagen (Netz/Registry, max. 3 Versuche), Container down, Postgres nicht healthy, `/healthz` ≠ 200 (TLS-Smoke). |
| **Sichere Behebung** | Ursache beheben, Setup erneut ausführen. Rückweg: exakt gepinnte Version in `setup-coder.sh` setzen und Setup erneut ausführen; alte Images sind bis zu manuellem `docker image prune` erhalten. Coder-Major-Updates nur mit verifiziertem Dump ([RESTORE.md](RESTORE.md)), nicht zusammen mit einem DB-Update. |

### E5. `reset-coder.sh` bricht ab: `Volume … wird noch von Container(n) benutzt`

| | |
|---|---|
| **Diagnose** | Meldung nennt die Container-ID; `sudo docker ps -a --filter volume=<name>` |
| **Erwartete Ursache** | Ein fremder Container (Workspace-Rest) hält das Volume. Der Check läuft **vor** `docker compose down` – es wurde nichts verändert. |
| **Sichere Behebung** | Fremden Container inventarisieren und bewusst entfernen (`sudo docker ps -a`, `docker rm …`), danach Reset erneut. Projekt-eigene Container sind von diesem Check ausgenommen. |

### E6. `reset-coder.sh` verweigert die Ausführung

| | |
|---|---|
| **Diagnose** | Meldung nennt den Grund: kein Terminal (Pipe/CI), Bestätigung falsch, oder Backup fehlgeschlagen. |
| **Erwartete Ursache** | Schutz vor unbeabsichtigter Zerstörung. |
| **Sichere Behebung** | Interaktiv ausführen und `RESET` eingeben. Ohne funktionierendes Backup nur nach Kenntnis des neuesten Backups mit `--force` **und** der zweiten Eingabe `RESET-OHNE-BACKUP`. Nie als Routine. |

### E7. Passwort-Rotation meldet einen Abbruch in Phase X

| | |
|---|---|
| **Diagnose** | Phasenname im Fehlertext (`Grafana-Reset`, `.env-Tausch`), `.env.bak.<ts>` |
| **Erwartete Ursache** | Zwischenzustand Grafana/.env. |
| **Sichere Behebung** | Skript erneut ausführen; es würfelt ein neues Grafana-Passwort und synchronisiert die `.env` (alter Stand: `.env.bak.<ts>`). Bleibt der Fehler bestehen, die genannte Phase, Container-Logs und die gesicherte `.env.bak.<ts>` prüfen, bevor weitere Passwortänderungen vorgenommen werden. |

### E8. Warnung: vorhandene Docker-Origin könnte automatische Engine-Updates aktivieren

| | |
|---|---|
| **Diagnose** | Setup-Warnung lesen; `apt-config dump \| grep -E 'Unattended-Upgrade::Origins-Pattern'`; `grep -rn 'o=Docker' /etc/apt/apt.conf.d/` |
| **Erwartete Ursache** | Eine ältere Setup-Version oder eine manuell geänderte APT-Datei erlaubt Docker-Origin-Pakete für unattended-upgrades. |
| **Sichere Behebung** | Das Setup entfernt seine frühere Datei automatisch, wenn sie unverändert ist. Bei einer geänderten/unverwalteten Datei erst den Eigentümer und Inhalt prüfen; keine fremde Origins-Konfiguration blind löschen. Zielzustand: Docker Engine wird in einem abgestimmten Fenster manuell aktualisiert (siehe [OPERATIONS.md](OPERATIONS.md) §7). |

---

## F. Restore

### F1. Import bricht mit Exit ≠ 0 ab

| | |
|---|---|
| **Diagnose** | Fehlermeldung von `psql` lesen (fehlerhafte SQL-Zeile, fehlende Extension, Versionsdrift) |
| **Erwartete Ursache** | `psql` läuft mit `-v ON_ERROR_STOP=1` und stoppt beim ersten Fehler – genau das ist gewollt. |
| **Sichere Behebung** | **STOPP**: Schritt 5 nicht ausführen, kein `up -d`, kein grüner Restore. Dump bzw. Version klären und erneut versuchen. Bei automatisierten Ketten zusätzlich `set -o pipefail`, sonst läuft ein fehlschlagendes `zcat` still durch. |

### F2. Datenprobe liefert nicht `1`

| | |
|---|---|
| **Diagnose** | `sudo docker exec coder-postgres psql -v ON_ERROR_STOP=1 -U coder -d coder -tAc "SELECT count(*) FROM restore_probe WHERE marker='RTO-PROBE-<datum>'"` |
| **Erwartete Ursache** | `0` = leere bzw. frisch erzeugte DB; `>1` = Sonde doppelt; psql-Fehler = Tabelle fehlt, weil ohne Sonde gebackupt wurde. |
| **Sichere Behebung** | Restore **nicht** anerkennen, rot bleiben, Dump/Verfahren prüfen ([RESTORE.md](RESTORE.md)). `SELECT 1` und `/healthz 200` sind ausdrücklich **keine** Bestätigung. Vor dem nächsten Probe-Backup die Sonde wie in den Voraussetzungen anlegen. |

### F3. Grafana-Login schlägt fehl nach Restore/Reset

| | |
|---|---|
| **Diagnose** | `sudo awk -F= '$1 == "GRAFANA_ADMIN_PASSWORD" { found = (substr($0, index($0, "=") + 1) != ""); exit } END { if (found) print "Grafana-Passwort ist gesetzt"; else print "Grafana-Passwort fehlt" }' /opt/coder/.env` – zeigt den Secret-Wert nicht an |
| **Erwartete Ursache** | Das Passwort gilt nur beim allerersten Start; ein Restore/Datenbanktausch ändert es nicht automatisch. |
| **Sichere Behebung** | Nach OPERATIONS §7 neu setzen und den neuen Wert im Passwort-Manager notieren. Nicht das alte Passwort im Klartext suchen oder in Logs posten. |

---

## G. Warnmeldungen und stille Zurücksetzungen

### G1. Hand-Änderung an generierter Datei ist nach dem Setup-Lauf weg

| | |
|---|---|
| **Diagnose** | Die eigene Änderung fehlt, die Datei enthält wieder die Setup-Version. Es gibt keine Drift-Warnung – `write_managed` ersetzt Abweichungen ohne Vorwarnung, die Hand-Änderung geht verloren. |
| **Erwartete Ursache** | Hand-Änderung an einer verwalteten Datei (Caddy-Snippet, Cron-Zeit, fail2ban-Drop-In `jail.d/10-coder-sshd.local`, Logrotate, SSH-Drop-In). |
| **Sichere Behebung** | Gewollte Änderung in `setup-coder.sh` aufnehmen (oder für SSH/fail2ban als vorrangiges eigenes Drop-In, z. B. `00-*.conf`) und Setup erneut ausführen – dauerhaft nur auf dem Server zu korrigieren, wird bei jedem Lauf verworfen. |

### G2. Passwort-Login: Setup meldet `OK` (D-SSH)

| | |
|---|---|
| **Diagnose** | `sudo sshd -T \| grep -iE '^(passwordauthentication\|kbdinteractiveauthentication\|permitrootlogin)'` |
| **Erwartete Ursache** | Passwort-Login ist bewusst dauerhaft aktiv (Entscheidung D-SSH) und im Setup-Drop-In `/etc/ssh/sshd_config.d/01-coder.conf` fixiert; der Abschlusscheck meldet ihn als `OK`. Die Netzvorgabe beschränkt SSH auf das Schulnetz. |
| **Sichere Behebung** | Kein Handlungsbedarf: D-SSH lässt Passwort-Login zu. Auf dem Schulserver starkes individuelles Passwort und fail2ban beibehalten, sicherstellen, dass SSH nicht öffentlich weitergeleitet wird. Eine Warnung ist nur bei `permitrootlogin yes` beabsichtigt (muss auf `prohibit-password`). Erst bei gewünschtem Schlüsselzugang: getesteter Key + zweiter Zugang, dann das Drop-In aus [SECURITY.md](SECURITY.md) Abschnitt 1 bewusst anlegen. |

### G3. Warnung: `ufw-IPv6-Pfad unklar (kein IPV6=yes …)`

| | |
|---|---|
| **Diagnose** | `grep IPV6 /etc/default/ufw` |
| **Erwartete Ursache** | `IPV6=no` → ufw gilt nur für IPv4, Dual-Stack-Annahme greift nicht. |
| **Sichere Behebung** | Ursache klären und dokumentieren (D-Firewall). Nicht still umschalten und so tun, als gälte dieselbe Policy für v6. |

---

## Niemals so „beheben"

| Verlockung | Warum nicht |
|---|---|
| `ufw disable` / Regeln löschen, bis es läuft | Öffnet den Host vollständig; Ursache gehört gefunden (A7, E1, E3). |
| `PasswordAuthentication yes` „vorübergehend“ ohne Key-Test | Brute-Force-Exposition; Härtung nur mit Key + Zweit-Zugang. |
| `--force` bei `reset-coder.sh` als Standardweg | Zerstört Daten ohne funktionierendes Backup. |
| Restore als erfolgreich werten, weil `/healthz` 200 liefert | Liveness ist kein Datenbeweis; Datenprobe muss `1` liefern (F2). |
| `gzip`-/Header-Fehler durch erneutes Überschreiben „reparieren“ | Ein unverifiziertes Backup ist kein Backup; erst die Ursache klären. |
| On-Demand-`ask` entfernen oder abschalten | Zerstört die Wildcard-Ausstellung; D-TLS-Entscheidung nötig (B3). |
| Generierte Dateien dauerhaft auf dem Server korrigieren | Beim nächsten Setup-Lauf werden sie neu geschrieben (G1). |
| Warnungen in Skripten entfernen, damit die Zusammenfassung grün wird | Das Setup meldet Fehler mit `exit 1`; grün ohne Prüfung ist kein Zustand. |
