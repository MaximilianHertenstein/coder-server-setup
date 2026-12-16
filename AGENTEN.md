# Coder-Zugänge und Deployment

| Ziel | Zugang | Verwendung |
|---|---|---|
| Schulserver | `https://coder.ghse-unterricht.de`, Coder-CLI mit berechtigter Anmeldung | Schulbetrieb. Agenten verwenden die CLI für den konkreten Auftrag des Betreibers. |
| Hetzner `2.29.11.30` | Root-SSH, Coder über einen SSH-Tunnel | Setup-, Workspace- und Restore-Tests mit synthetischen Daten. |
| GitHub | Repo und Actions | Der Betreiber committet und pusht. Das Deploy-Secret liegt in GitHub; der Agent braucht weder Git-Push- noch Repo-Admin-Rechte. |

Host-Wartung am Schulserver macht der Betreiber über SSH aus dem Schulnetz.
Die Coder-CLI verwaltet Coder; sie ersetzt keinen SSH-Zugang zur VM.
Zugangsdaten gehören in einen Passwort-Manager, eine Umgebungsvariable
oder eine `600`-Datei außerhalb des Repos. Diagnoseausgaben zum Teilen:
[pseudonymisierte Diagnose](tools/README.md#pseudonymisierte-diagnose).

## 3.1 Hetzner: Zugang für den Agenten

Für Workspace-Tests muss der Agent im Workspace die Test-Instanz erreichen.
Für Templates mit Docker-Bridge-Netz ergänze im **Teststack** beim Dienst
`coder` den Port und ersetze in der vorhandenen `environment`-Liste nur
`CODER_ACCESS_URL`:

```yaml
ports:
  - "172.17.0.1:3000:3000"
environment:
  - CODER_ACCESS_URL=http://172.17.0.1:3000
```

`172.17.0.1` ist das Gateway des Docker-Bridge-Netzes auf dem Testhost.
Danach `docker compose -f /opt/coder/docker-compose.yml up -d coder` und
den Test-Workspace neu bauen. Das Setup setzt den Override beim nächsten
Lauf zurück. Dann auch Test-Caddy wieder stoppen:

```bash
docker compose -f /opt/coder/docker-compose.yml stop caddy
systemctl stop coder-image-pull.timer
```

Der Timer darf auf dem kleinen Testhost aus bleiben. Prüfe vor Builds den
Platzbedarf. Die Produktionsdomain bleibt dem Schulserver vorbehalten.

```bash
ssh -N -L 127.0.0.1:3000:172.17.0.1:3000 root@2.29.11.30
```

Auf dem eigenen Rechner eine separate Testsession für
`CODER_URL=http://127.0.0.1:3000` verwenden. Die Linux-CLI liest bei
einem URL-Wechsel weiterhin den Token aus dem bisherigen Verzeichnis.
Darum vor dem Login ein eigenes `CODER_CONFIG_DIR` setzen und einen
eventuell exportierten `CODER_SESSION_TOKEN` aus der Umgebung entfernen.
Der Agent kann sich per Root-SSH selbst einen kurzlebigen Test-Token
beschaffen. Test-Workspaces mit `--stop-after 1h` anlegen, danach
Workspaces löschen, Test-Token widerrufen und Tunnel schließen.

Für [netzlose Workspaces](OPERATIONS.md#13-unterrichts-workspaces-ohne-internetzugang)
läuft der Agent über den Unix-Socket zu Caddy. Dafür einen
HTTPS-Testhostnamen und ein im Test-Workspace vertrauenswürdiges
Zertifikat verwenden (auf dem Testhost genügt ACME-Staging, wenn die
Staging-Wurzel im Test-Image liegt). Der direkte HTTP-Zugang über
`172.17.0.1` gilt hier nicht. Das Workspace-Netz muss eine
Nicht-Loopback-Adresse haben (internes Bridge-Netz ohne Default-Route);
mit `network_mode = "none"` meldet Tailscale das Netz als „down“ und der
Agent verbindet nie. Paketinstallation testet man über den zweiten
Socket `/run/coder-package-relay/proxy.sock`; ohne ihn startet der
Workspace weiterhin, nur `pip` und `mvn` bleiben offline.

## 3.2 Schulserver: Deploy-Konto

Die CI verwendet das vorhandene Konto `template-admin` mit der Rolle
`template-admin`. Als Owner den 90-Tage-Token erstellen:

```bash
coder login https://coder.ghse-unterricht.de
coder tokens create --user template-admin -n github-actions --lifetime 90d \
  --scope coder:templates.author --scope coder:templates.build \
  --scope organization:read --scope user:read
```

Als GitHub-Secret `CODER_SESSION_TOKEN` speichern. `organization:read` und
`user:read` braucht der CLI-Push für die Organisationsauflösung.
`user:read` erlaubt auch das Lesen der Nutzerliste; der Token gibt keine
Schreibrechte an Konten oder Workspaces. Bei 403 die fehlende Berechtigung
eingrenzen. Alte oder temporäre Tokens mit `coder tokens rm <id>` widerrufen.

## 3.3 CI und Coder-CLI

Der reguläre Release läuft nach geprüftem Push auf `main` über die
[Template-CI](https://github.com/MaximilianHertenstein/coder_templates/blob/main/README.md#ci).
Der Job verwendet das GitHub-Environment `production`. Dessen Regeln
gelten; `Required reviewers` ist optional.

Auf konkreten Auftrag kann der Agent die vorhandene Coder-CLI auch am
Schulserver nutzen, etwa für einen gezielten Template-Push. Den Eingriff
mit der CI abstimmen und aus dem Template-Repo ausführen. Für
vorinstallierte Images muss der Versions-Tag bereits abrufbar sein.
Beispiel für ein **bestehendes** Template (`TEMPLATE` und `VERSION_NAME`
vorher setzen):

```bash
CODER_URL=https://coder.ghse-unterricht.de coder templates push "$TEMPLATE" \
  --directory "./$TEMPLATE" --activate=false --name "$VERSION_NAME"
```

Nach Prüfung in der Coder-UI aktivieren oder
`coder templates versions promote --template "$TEMPLATE" --template-version "$VERSION_NAME"`
am selben Ziel ausführen. Für den Rückweg die vorherige Version aktivieren.

## 4. Setup und Templates testen

Nur für vollständige Setup-Proben auf Hetzner. Übertrage nur die von Git
erfassten Quellen aus dem Arbeitsverzeichnis. Ein rekursives `rsync tools`
würde auch ignorierte Klassen-PDFs mit Passwörtern kopieren.

```bash
git ls-files -z -- setup-coder.sh setup.conf.example 'scripts/*.sh' 'tests/*.sh' 'tools/*.sh' RESTORE.md |
  rsync -a --from0 --files-from=- . root@2.29.11.30:/root/coder-server-setup/
```

Vor beiden Setup-Läufen auf dem Testhost die Testdomain, `ACME_EMAIL`
und die Staging-CA über `setup.conf` oder die Umgebung setzen.

```bash
ssh root@2.29.11.30 'cd /root/coder-server-setup && ./setup-coder.sh && ./setup-coder.sh'
```

Danach [Betriebschecks](OPERATIONS.md#5-gesundheit-prüfen): `sshd -T`,
`ufw status numbered` (Docker-SSH-Deny einmal vor Allow), `iptables -S
DOCKER-USER` (ein Drop je Zielnetz), Grafana auf Loopback, Cron,
`coder-image-pull.timer` und geladene Prometheus-Regeln. Caddy auf dem
Testhost wieder stoppen. Restore-Proben nach [RESTORE.md](RESTORE.md).

Templates im Schwesterrepo mit `coder templates push` und passendem
Image auf der Testinstanz bereitstellen. Einen Test-Workspace starten;
Agent/App im Browser, Werkzeuge, Vorlagen und Dateierhalt prüfen.
`test-workspaces.sh up/check/down` ist im
[Template-README](https://github.com/MaximilianHertenstein/coder_templates/blob/main/README.md#lokal-testen)
beschrieben. Gib keine Rohlogs mit Namen, Tokens oder Workspace-Inhalten
weiter.
