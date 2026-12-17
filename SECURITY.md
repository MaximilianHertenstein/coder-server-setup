# Sicherheit und Betriebsentscheidungen

Workspace-Nutzer sind nicht vertrauenswürdig. Änderungen an Templates
gegen die [Template-Allowlist](#8-template-allowlist) prüfen.

## 1. SSH

**D-SSH:** SSH bleibt auf das Schulnetz beschränkt. `01-coder.conf`
setzt `PasswordAuthentication yes`, `KbdInteractiveAuthentication yes`
und `PermitRootLogin prohibit-password`. Das Setup prüft mit `sshd -T`.
Die SSH-Ports kommen aus der wirksamen Konfiguration. UFW verwendet
`allow`, damit `limit` die geteilte Schul-NAT nicht drosselt. Zusätzlich
sperrt das Setup den Docker-Adresspool der Unterrichts-Workspaces (Standard
`198.18.0.0/16`) auf allen SSH-Ports; sonst erreicht ein Workspace den
Host-SSH über sein Bridge-Gateway. SSH-Sperren für frühere Pools bleiben
beim Poolwechsel bestehen, weil Docker bestehende Netze nicht umnummeriert.
Die Netzgrenze liegt am Schulrouter; auf Hosts mit öffentlicher IP (z. B. Hetzner) ist
schlüsselbasierter SSH oder eine externe Quellbeschränkung Pflicht.
Fail2ban sperrt nach 5 Fehlversuchen in 10 Minuten zunächst für eine
Stunde. Default für `FAIL2BAN_IGNORE_IP`: `127.0.0.1/8 ::1`. Bei Bedarf
nur vertrauenswürdige Admin-Adressen ergänzen.

Optional auf Wunsch des Betreibers: Schlüssel-Login in einer zweiten
Sitzung testen und Konsolenzugang bereithalten. Dann per vorgezogenem
Drop-in auf Key-only umstellen:

```bash
sudo tee /etc/ssh/sshd_config.d/00-coder-hardening.conf >/dev/null <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
sudo sshd -t && sudo systemctl reload ssh
```

Vor dem Abmelden eine neue Schlüssel-Sitzung öffnen. Falls sie scheitert,
über die alte Sitzung oder Konsole das Drop-in entfernen und erneut
`sudo sshd -t && sudo systemctl reload ssh` ausführen.

## 2. Zugangsdaten

`/opt/coder/.env` und `/opt/coder/oidc.env`: `root:root`, `600`.
Das Setup verlangt beide Passwörter genau einmal in einer regulären
`.env` und korrigiert die Dateirechte. Es ignoriert gleichnamige
Umgebungsvariablen. `POSTGRES_PASSWORD` muss hexadezimal sein;
Grafanas Passwort ist frei wählbar.
Passwörter, Tokens, private Schlüssel, Dumps und Klassen-PDFs gehören
außerhalb von Git und in keine teilbaren Logs oder Tickets.

```bash
sudo stat -c '%a %U:%G %n' /opt/coder/.env /opt/coder/oidc.env /opt/coder/backups
```

Verfahren: [Grafana](OPERATIONS.md#grafana-passwort-rotieren),
[IServ](OPERATIONS.md#3-iserv-oidc), [Restore](RESTORE.md).

### Wartungszugang

Die [Coder-API](https://github.com/coder/coder/blob/v2.39.7/coderd/workspaces.go)
liefert mit einem Workspace auch `owner_name`. Deshalb bleibt der
Coder-Token auf dem Host. Caddy leitet `/maintenance/v1/*` am Hauptnamen
an einen Unix-Socket (`root`, `600`). Der Dienst läuft unter einer eigenen
systemd-Identität, ohne Docker-Zugriff, mit IP-Zugriff nur auf Loopback.
Er liest den Token und die Schlüsselprüfsummen über `LoadCredential`.

Der Dienst baut die Antworten aus erlaubten Feldern neu auf. Er gibt
Template-Versions-IDs aus, ersetzt Workspace-IDs durch HMAC-Pseudonyme
und zeigt für unbekannte Templates nur `other`. Aus Fehlermeldungen
übernimmt er ausschließlich feste Kategorien. Die Daten bleiben
pseudonym: Wer den Unterricht kennt, kann einzelne Workspaces anhand
von Status, Template und Zeitpunkt eventuell zuordnen.

Der [Coder-Scope](https://github.com/coder/coder/blob/v2.39.7/coderd/rbac/scopes.go)
`coder:workspaces.operate` erlaubt intern mehr als die drei freigegebenen
Aktionen. Die zeitliche Schreibgrenze gilt am Wartungsdienst. Wer den
Coder-Token, eine Admin-Sitzung, SSH-Zugang zum Host oder Zugriff auf die
Deployment-Pipeline hat, kann diese Grenze umgehen. Das Wartungskonto
braucht deshalb eine eigene, getrennte Arbeitsumgebung.
[Einrichtung und Widerruf](OPERATIONS.md#wartungszugang-ohne-schülernamen).

## 3. TLS und SNI

**D-TLS:** Caddy terminiert TLS und leitet an `coder:3000` weiter.
Der Hauptname bekommt ein reguläres Zertifikat. Workspace-Subdomains
bekommen ihr Zertifikat beim ersten Aufruf (On-Demand TLS).

Der `ask`-Endpunkt liegt im Caddy-Container auf `127.0.0.1:9123`.
Er akzeptiert genau eine Ebene unter der Coder-Domain mit mindestens
zwei `--`-Trennern, etwa `8080--main--ws--user.coder.ghse-unterricht.de`.
Der Hauptname, `evil.coder.…` und verschachtelte Namen ergeben 404.
Der Filter prüft das Format. Er prüft weder die Existenz des
Workspaces noch den Zugriff des Anfragenden.

Neue App-Namen können beim ersten Aufruf einige Sekunden länger brauchen.
Das Let's-Encrypt-Limit von 50 neuen Zertifikaten pro registrierter
Domain und Woche gilt gemeinsam für `ghse-unterricht.de`. Die lokale
Sichtung erfasst nur diese Caddy-Instanz:

```bash
sudo docker exec coder-caddy sh -c "find /data/caddy/certificates -name '*.crt' -mtime -7" | wc -l
sudo docker logs coder-caddy --tail=100 2>&1 | grep -iE 'acme|limit|error'
```

DNS-01 ist der Fallback, wenn der Schul-Proxy Challenges dauerhaft
blockiert oder das Budget nicht reicht. Dafür braucht es All-Inkl/KAS
vom Domainverwalter und ein Caddy-Image mit `caddy-dns/all-inkl`;
das Standard-Image enthält dieses Modul nicht. Die 80/443-Verbindung
für Nutzer bleibt erforderlich.

## 4. Firewall

**D-Firewall:**

- UFW: `deny incoming`, `allow outgoing`, Web `80/tcp`, `443/tcp` und
  `443/udp`. Vor dem `allow` jedes SSH-Ports steht einmal der Deny für
  Docker-Quellen aus `172.16.0.0/12`. Vorhandene fremde SSH-Regeln
  bleiben; die alte eigene `limit 22/tcp` wird nach dem Allow entfernt.
  Unlesbarer UFW-Status bricht vor Firewall-Änderungen ab.
- `DOCKER-USER`: zuerst `RETURN` für `RELATED,ESTABLISHED`, damit
  Antworten an das Schulnetz durchkommen. Danach je ein `DROP` nach
  `10.0.0.0/8` und `192.168.0.0/16`. Internet und Docker-Netze bleiben
  erreichbar. Die [OIDC-Ausnahme](OPERATIONS.md#3-iserv-oidc) gilt nur
  fürs Compose-Netz. Die Compose-Netze verwenden kein IPv6.
- Unterrichts-Workspaces erreichen ausschließlich Coder und den lokalen
  Paket-Proxy. Jeder Workspace verwendet ein eigenes internes
  Docker-Bridge-Netz (`internal = true`) ohne Default-Gateway und ohne
  Internet. Die erlaubten [Host-Pfade](#erlaubt) sind schreibgeschützt.
  Der Host reserviert für die Workspace-Netze einen
  eigenen Docker-Adresspool (`default-address-pools`, Standard
  `198.18.0.0/16` mit `/24` pro Workspace); der Docker-Standardpool reicht
  nur für wenige Netze. Der Bereich darf nicht im Schulnetz liegen
  oder eine On-Link-Route bzw. einen Nameserver des Hosts überlappen.
  Der Coder-Socket leitet fest zu Caddy auf `127.0.0.1:443` weiter; TLS
  wird mit dem regulären Coder-Hostnamen geprüft. Der Paket-Socket führt
  zu Squid auf `127.0.0.1:3128`, der ausschließlich PyPI und Maven Central
  durchlässt und alles andere mit 403 abweist. Workspace-Apps laufen lokal
  und sind über Coder erreichbar.
- `network_mode = "none"` ist kein Ersatz dafür: Tailscale hält das Netz
  ohne Nicht-Loopback-Adresse für „down“, baut keine DERP-Verbindung auf,
  und coderd erreicht den Agenten nicht. Das interne Bridge-Netz liefert
  die Adresse, aber keine Route nach außen.
- Docker-`ports:` können UFW umgehen. Neue lokale Dienste deshalb an
  `127.0.0.1` binden. Caddy ist der einzige öffentliche Listener.
  Grafana braucht keine UFW-Regel. Bei `IPV6=no` gilt die UFW-Policy
  nur für IPv4; das Setup warnt.

```bash
sudo ufw status numbered
sudo fail2ban-client status sshd
sudo iptables -S DOCKER-USER
ss -tlnp
```

## 5. Host und Updates

Debian-Sicherheitsupdates laufen automatisch;
[Wartungsfenster und Reboot](OPERATIONS.md#7-wartung) regeln die Termine.
Das Setup prüft den Docker-APT-Fingerprint und installiert fehlende
Docker-Pakete mit `--no-upgrade`. Docker-Engine und Compose-Plugin
werden bewusst manuell aktualisiert. Container-Logs sind auf
`json-file`, 10 MB × 3, begrenzt. Eine fremde `daemon.json` ohne
Log-Limits muss der Betreiber ergänzen
([A10](TROUBLESHOOTING.md#a10-docker-log-limits-fehlen)).

## 6. Docker-Netzwerk und Listener

**D-Socket:** Coder benutzt den Docker-Socket schreibbar mit passender
Docker-GID. Zugriff auf den Socket ist host-root-äquivalent. cAdvisor
erreicht den Socket über den lesenden `/var/run`-Mount; dieser
beschränkt die Docker-API nicht auf Lesezugriffe. cAdvisor hat keinen
Host-Port. Der Socket bleibt auf diesem Host; daher ist die
[Template-Allowlist](#8-template-allowlist) Dauerregel.

Caddy veröffentlicht 80/443. Coder (`3000`), PostgreSQL und cAdvisor
haben keine Host-Ports. Prometheus (`9090`), node-exporter (`9100`)
und Grafana (`3001`) laufen auf Loopback. node-exporter hat das Host-PID-
Namespace und lesende Host-Mounts, aber kein Host-Netz; seine
Netzwerkzähler bilden den Container-Namespace ab.

Hinter Caddy sieht Coder dessen Container-IP. Für `X-Forwarded-For`
vertraut Coder nur Loopback und dem IPv4-Subnetz von `coder_default`.
Das Setup prüft die Compose-Labels und übernimmt das konkrete Subnetz,
auch wenn Docker es aus dem Workspace-Pool zugeteilt hat. In diesem Netz
laufen nur Stack-Dienste. Ein kompromittierter Compose-Dienst könnte die Kopfzeile
weiterhin fälschen; wer diese Restgrenze schließen will, gibt Caddy
eine feste IP und setzt `CODER_PROXY_TRUSTED_ORIGINS` auf genau diese
`/32`.

## 7. Weitere Entscheidungen

| Entscheidung | Regel |
|---|---|
| D-Agenten | Hetzner für Tests; beauftragter Zugriff auf Produktion per [Coder-CLI](AGENTEN.md#33-ci-und-coder-cli). Reguläre Releases über CI. |
| D-Pakete | Der lokale Proxy (`/run/coder-package-relay` → Squid `127.0.0.1:3128`) erlaubt nur CONNECT auf Port 443 zu `pypi.org`, `files.pythonhosted.org`, `repo.maven.apache.org` und `repo1.maven.org`. Squid prüft den Zielnamen, nicht den Inhalt des Tunnels. |
| D-KI | KI-Coding-Agenten sind in allen Schul-Workspaces dauerhaft untersagt. `CODER_AI_GATEWAY_ENABLED=false` und `CODER_AI_GATEWAY_ALLOW_BYOK=false` sperren Coder Agents und eigene Schlüssel serverseitig ([Abschalten](OPERATIONS.md#14-ki-gateway-abschalten-und-prüfen)). Netzisolation und Allowlist-Proxy sperren Cloud-Dienste. PyPI erlaubt die Installation von KI-SDKs; ohne erreichbare API bleiben sie funktionslos. Der verwaltete Editor verwendet vorinstallierte Erweiterungen. Lokal ausführbare Modelle bleiben möglich und sind ohne Modell-Hub unpraktisch. KI auf privaten Geräten liegt außerhalb dieser Kontrolle. Bei [Klassenarbeiten](OPERATIONS.md#12-klassenarbeiten-ohne-ki) auch den Prüfungsrechner und die Ausführungswege absichern. |
| D-OIDC | [IServ](OPERATIONS.md#3-iserv-oidc) mit E-Mail-Verifikation und lokaler Passwort-Anmeldung. |
| D-Offsite | [Backups](OPERATIONS.md#8-backup) separat vom Host und verschlüsselt ablegen; Umsetzung offen. |
| D-Update-Fenster, D-Reboot-Fenster | [Wartungsfenster](OPERATIONS.md#7-wartung) und [Nachtplan](OPERATIONS.md#9-automatische-aufgaben). |
| D-Monitoring | [Alarme und Mailkanal](OPERATIONS.md#6-logs-und-monitoring). |

## 8. Template-Allowlist

Workspace-Konten sind nicht vertrauenswürdig. Der Docker-Socket im
Coder-Dienst ist host-root-äquivalent. Die folgenden Grenzen gelten
dauerhaft für Unterrichts-Templates.

### Verboten im Workspace

- Docker-Socket, auch `:ro`; sensible Host-Mounts wie `/`, `/etc`, `/root`
  und `/opt/coder`.
- `privileged`, zusätzliche Host-Capabilities wie `SYS_ADMIN`/`NET_ADMIN`,
  `pid: host`, `network_mode: host`, `ipc: host`. Ein dokumentierter
  Host-Netz-Workaround beim **Image-Build** ist kein Host-Netz für den
  laufenden Workspace.
- Gemeinsames Netz mit Stack-PostgreSQL. Geräte oder GPU nur mit
  dokumentiertem Unterrichtsgrund.

### Erlaubt

Eigene, interne Bridge-Netze (`internal = true`, kein Default-Gateway,
kein Internet) und Workspace-Volumes. Unterrichts-Templates binden
`/run/coder-workspace-relay` und `/run/coder-package-relay` lesend ein;
die Sockets erreichen nur Coder und den lokalen Paket-Proxy. Der
Paket-Proxy lässt ausschließlich PyPI und Maven Central durch;
`HTTP(S)_PROXY` zeigt auf den lokalen Socat vor dem Socket.

Nur `java-intellij` darf zusätzlich `/opt/coder-idea/<Version>` als
`/opt/idea` schreibgeschützt einbinden. Der Ordner enthält ausschließlich
das von root installierte, per SHA-256 geprüfte JetBrains-Backend.
Profile und Projektdateien liegen im jeweiligen Home-Volume.

`network_mode = "none"` ist für Coder-Workspaces unbrauchbar: Tailscale
wertet das Netz als „down“, solange keine Nicht-Loopback-Adresse existiert
(`AnyInterfaceUp`), baut dann keine DERP-Verbindung auf, und coderd erreicht
den Agenten nicht. Editor, Terminal und Apps bleiben unerreichbar. Das
interne Bridge-Netz liefert die nötige Adresse, aber weder Route noch DNS
nach außen.

CPU- und RAM-Limits sind Pflicht; die Werte stehen in der jeweiligen
`main.tf`.

### Abnahme pro Template

1. Mounts, Capabilities, Netz und Limits im Template prüfen.
2. Im gestarteten Workspace prüfen: kein Docker-Socket, keine fremden
   Container und kein Zugriff auf `postgres:5432`.
3. Unterrichtsbeispiel mit repräsentativer Last ausführen
   und zeigen, dass CPU und RAM reichen.
4. Template-Version, Prüfer, Datum und Ergebnis festhalten.
