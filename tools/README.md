# Werkzeuge für den Betrieb

Die Skripte laufen auf dem Betreiber-Rechner. Für Klassenkonten:
`curl`, `jq`, beim Anlegen zusätzlich `typst`, und ein kurzlebiger
Owner-Token. Ziel ist standardmäßig `https://coder.ghse-unterricht.de`;
`CODER_URL` setzt ein anderes Ziel.

```bash
coder login https://coder.ghse-unterricht.de
coder tokens create -n klasse-10a --lifetime 1h
```

Token am Prompt verdeckt eingeben oder über `CODER_SESSION_TOKEN`
bereitstellen. Nach dem Lauf mit `coder tokens rm <id>` widerrufen.

## Klasse anlegen

```bash
./tools/create-class-accounts.sh --class 10a --count 25 --dry-run
./tools/create-class-accounts.sh --class 10a --count 25
```

Ohne Flags fragt das Skript Klasse und Anzahl ab. `--dry-run` erzeugt
nur ein Vorschau-PDF ohne API-Aufruf. Der echte Lauf legt `10a-01`
bis `10a-25` als aktive `member`-Konten der Default-Organisation an,
mit lokalen Passwörtern und Adressen wie `10a-01@ghse.de`. Ein
Postfach ist für die Passwort-Anmeldung nicht nötig.

Vorhandene Konten werden übersprungen. `--reset` setzt neue Passwörter
und nimmt sie wieder ins PDF auf. `--email-domain` betrifft nur neue
Konten; im PDF steht die tatsächliche Adresse. Pro Schuljahr einen
eindeutigen Klassennamen wählen, z. B. `10a-2026`. Optionen: `--help`.

Das PDF enthält Klartext-Passwörter und hat Modus `600`. Nur lokal
aufbewahren; nach der Ausgabe Datei löschen und überschüssige
Ausdrucke vernichten.

## Klasse löschen

**Löscht Konten und Workspaces endgültig.** Erst die Auswahl anzeigen:

```bash
./tools/delete-class-accounts.sh --class 10a --dry-run
```

Für den freigegebenen Lauf `--dry-run` weglassen und den Klassennamen
bestätigen. Der Filter trifft nur `<klasse>-<nummer>`. Owner,
Service-Accounts und das eigene Konto sind geschützt. Das Skript
sperrt die Konten, wartet auf alle Workspace-Löschungen und löscht
erst danach die Konten. Nach einem Timeout (Standard 600 s) können
Konten gesperrt bleiben; ein erneuter Lauf setzt das Aufräumen fort.
`--yes` überspringt die interaktive Bestätigung nur zusammen mit
`--confirm-class <klasse>`; der Wert muss exakt dem Klassenname entsprechen.

Für einzelne Konten: `coder users suspend <name>` erhält die
Workspaces. Vor `coder users delete <name>` die Workspaces des
Kontos klären.

## Pseudonymisierte Diagnose

```bash
./tools/diagnose.sh --since 24h
```

Braucht Coder-CLI mit passenden Leserechten und `jq`.
`CODER_URL` oder der gespeicherte CLI-Login bestimmt das Ziel.
Der Bericht zeigt Schema, Host, Port, Workspace-IDs (`ws-<id>`),
Status, Zeiten und feste Fehlerklassen. Unbekannte Fehler bleiben
`other`. Namen, freie Fehlertexte und Build-Logs bleiben lokal.
IDs sind weiterhin zuordenbar.

`--limit` begrenzt die geladenen Jobs (Standard 200).
`--from-json <dir>` liest `workspaces.json` und `jobs.json` offline.
Diese Rohdateien nicht weitergeben.

## Workspaces auf eine neue Template-Version heben

```bash
./tools/update-workspaces.sh --template sql
./tools/update-workspaces.sh --template sql --workspace WORKSPACE_ID --limit 1 --apply
```

Standard ist der Trockenlauf. `--apply` setzt nur gestoppte Workspaces
per Stop-Build auf die aktive Version; `coder update` würde sie
starten. Nutze bei mehrdeutigen Namen die vollständige Workspace-ID.
Pro Auftrag prüft das Skript Status und Versionen erneut. Ändert sich
die aktive Version, zuerst einen neuen Trockenlauf machen.

Im Wartungsfenster ausführen: Statusprüfung und Auftrag sind nicht
atomar, ein Nutzerstart kann dazwischenliegen. Bei unbestätigtem
Auftrag oder unbekanntem Status endet der Lauf mit Exit 75 und nennt
die Workspace- bzw. bekannte Build-ID. Der Build kann noch laufen;
vor einem Retry seinen Status prüfen. Standard-Timeout: 600 s je
Build. `--from-json` liest offline `workspaces.json` und
`templates.json` und ist mit `--apply` unvereinbar.

Voraussetzungen: `coder`, `curl`, `jq`, passender CLI-Login oder
`CODER_URL` und `CODER_SESSION_TOKEN`.

## Rollout-Vorabprüfung

Vor dem Aktivieren neuer Template-Versionen auf dem Coder-Host als root.
Nötig sind `docker`, `jq`, `python3`, `socat`, `ufw` und `iptables`:

```bash
sudo env DOMAIN_CODER=coder.ghse-unterricht.de ./tools/check-workspace-connectivity.sh
```

Das Skript prüft beide Relay-Sockets samt Rechten, dass Squid nur auf
`127.0.0.1:3128` lauscht, den Docker-Adresspool und ein echtes
Workspace-Netz (auch: liegt es im konfigurierten Pool?), die
UFW-SSH-Sperre für den Workspace-Pool, die DOCKER-USER-Sperren, das
abgeschaltete KI-Gateway sowie echte Anfragen: Coder über den
Relay-Socket, PyPI und Maven Central über den Paket-Proxy, und die
Abweisung von `example.com` und `api.openai.com` mit 403. Es legt für
die Pool-Prüfung nur ein temporäres Docker-Netz an und entfernt es
wieder; sonst verändert es nichts. Es beendet sich mit Exit 1, solange
ein Punkt fehlt. Erst danach Templates pushen.

Der Adresspool ist Pflicht: Jeder laufende v3-Workspace bekommt ein
eigenes internes Docker-Netz. Der Docker-Standardpool reicht nur für
etwa 15 Netze; danach scheitert der Start mit „all predefined address
pools have been fully subnetted“. Das Setup legt deshalb
`default-address-pools` in `/etc/docker/daemon.json` an (Standard
`10.201.0.0/16`, `/24` pro Workspace = 256 Netze). Die Änderung wird
erst nach `sudo systemctl restart docker` wirksam; laufende Container
werden dabei kurz gestoppt.
