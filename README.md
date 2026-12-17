# Coder-Server-Setup

`setup-coder.sh` richtet Coder für den Informatikunterricht auf Debian 13
ein: Docker, PostgreSQL, Caddy mit TLS, Monitoring, Firewall und tägliche
Datenbank-Backups. Die laufende Konfiguration liegt in `/opt/coder`.

**Produktion:** [coder.ghse-unterricht.de](https://coder.ghse-unterricht.de).
IServ-Anmeldung und die lokale Passwort-Anmeldung sind aktiv. SSH ist
auf das Schulnetz beschränkt. Zugang, Netzweg und Abnahme:
[OPERATIONS.md](OPERATIONS.md#11-inbetriebnahme-am-zielserver).

| Wenn du … | Lies … |
|---|---|
| den Server prüfen, warten oder IServ einrichten willst | [Betrieb](OPERATIONS.md) |
| Wartung ohne Schülernamen freigeben willst | [Wartungszugang einrichten](OPERATIONS.md#wartungszugang-ohne-schülernamen) |
| Daten zurückspielen willst | [Restore](RESTORE.md) |
| eine Fehlermeldung suchst | [Fehlerbilder](TROUBLESHOOTING.md) |
| SSH, TLS, Firewall oder Workspace-Isolation änderst | [Sicherheitsregeln inkl. Template-Allowlist](SECURITY.md) |
| auf Hetzner testest oder Coder-CLI/CI am Schulserver nutzt | [Zugänge und Deployment](AGENTEN.md) |
| Klassenkonten, Diagnosen oder Workspace-Updates verwaltest | [Werkzeuge](tools/README.md) |
| mit Unterrichts-Templates arbeitest | [coder_templates](https://github.com/MaximilianHertenstein/coder_templates) |

## Schneller Einstieg

Vor dem ersten Lauf: Debian 13 (`trixie`), `sudo`, zweiter Zugang zur VM,
freier Plattenplatz, ausgehender Zugriff auf Paketquellen und Registries.
Kläre DNS und Portweiterleitung nach der
[Netz-Checkliste](OPERATIONS.md#11-inbetriebnahme-am-zielserver).

```bash
git clone https://github.com/MaximilianHertenstein/coder-server-setup.git
cd coder-server-setup
cp setup.conf.example setup.conf
```

In `setup.conf` ist `ACME_EMAIL` Pflicht. Ohne Wert bricht das Setup vor
Änderungen ab. `DOMAIN_CODER` ist optional und zeigt standardmäßig auf den
Schulserver. Konfiguriere für Tests eine eigene Adresse.

```bash
sudo ./setup-coder.sh
```

Lege bei einer Neuinstallation sofort das Erstkonto an, bevor du die URL
weitergibst. Wer sich zuerst registriert, wird Owner. Das Passwort kann
das Setup interaktiv abfragen; alle Varianten stehen unter
[Erstkonto](OPERATIONS.md#erstkonto-und-abnahme).

Erfolg: Exit 0, kein `[FEHLER]`, `/healthz` liefert über den vorgesehenen
HTTPS-Weg 200 und das erste Backup ist vorhanden. Fehlen DNS oder
Weiterleitung noch, warnt das Setup; wiederhole den Lauf nach der Freigabe.
Sichere die Zugangsdaten separat und probe den [Restore](RESTORE.md) auf
einer isolierten VM.

## Testen

Die [lokalen Testbefehle](AGENTS.md#tests) brauchen keinen
Produktionszugriff. Optionale Compose- und Caddy-Prüfungen brauchen
Docker. Für Änderungen am Setup folgen zwei vollständige Läufe auf dem
[Testhost](AGENTEN.md#4-setup-und-templates-testen).

Prüfstand 2026-12-17: 20 Testdateien, 644 lokale `PASS`, 0 `FAIL`.
Auf Hetzner liefen zwei Setup-Durchgänge ohne Warnungen oder Fehler.
Alle 16 Vorabprüfungen waren erfolgreich. Beim [Restore](RESTORE.md#versionen-und-wiederholung)
stimmten die Testmarke und die Anzahl der Konten und Workspaces.
Über den Wartungszugang ließ sich ein synthetischer Workspace stoppen,
im gestoppten Zustand aktualisieren und wieder starten. Nach dem Widerruf
lehnte der Dienst weitere Änderungen ab.

Auf Hetzner akzeptierte Squid die Konfiguration. Über den Proxy ließen sich ein
Python-Wheel und eine Maven-POM abrufen. HTTP, Port 8443 und eine
nicht freigegebene Subdomain erhielten 403.

Mit nachgestellter `10.0.0.0/8`-Route scheiterte der Docker-Start auf
Hetzner wie in der Schule am Pool `10.201.0.0/16`. Nach dem Neustart
mit Standardpools und dem Wechsel auf `198.18.0.0/16` blieben die alte
SSH-Sperre, das Compose-Netz und das Datenbank-Volume erhalten. Der
v3-Test-Workspace startete wieder mit seinem Volume und seiner Testdatei.
Im HTML/CSS-v3-Workspace waren Host-SSH gesperrt, der Paket-Proxy
erreichbar und der Startalarm sichtbar.

Schulserver 2026-12-06: Pool `198.18.0.0/16` aktiv, Vorabprüfung 16/16,
SSH und IServ mit Testkonten geprüft, ein zuvor fehlgeschlagener Workspace
gestartet. Alle 83 Workspaces stehen auf `stopped`.

## Offene Punkte – wer macht was

| Aufgabe | Wer | Anleitung |
|---|---|---|
| Proxmox-Backup um 02:00 auf anderem Storage/Host einrichten. Workspace-Volumes einbeziehen und den Restore samt VM-Boot, Login und Wiederherstellungszeit prüfen. Restore/Reset unter Last separat auf dem Testhost proben. | Betreiber | [Restore](RESTORE.md) |
| Verschlüsselten monatlichen Offsite-Pull für Datenbank und `.env` einrichten. | Betreiber | [Backup](OPERATIONS.md#8-backup) |
| Workspace-App vom Schulnetz aus ist mit eigenem Konto geprüft (DNS, Zertifikat, Agent, Editor). Offen: Labels und Volumes für eine Reset-Probe inventarisieren. | Betreiber | [Reset](OPERATIONS.md#komplett-reset) |
| Container-DNS mit Schul-Resolvern reparieren, danach Template-Workarounds entfernen. | Betreiber | [Docker-DNS](TROUBLESHOOTING.md#b7-workspace-agent-app-502404-oder-leerer-editor) |
| Paket-Proxy ist auf dem Schulserver ausgerollt; Vorabprüfung 16/16. Offen: `pip install` und `mvn` ohne `-o` aus einem Schul-Workspace prüfen; fremde Ziele müssen 403 liefern. | Betreiber | [Netzlose Workspaces](OPERATIONS.md#13-unterrichts-workspaces-ohne-internetzugang) |
| Das IntelliJ-Image ist öffentlich. Vor dem ersten Workspace-Start das Backend installieren, dann Gateway mit neuem und bestehendem Profil testen. | Betreiber | [Java mit IntelliJ](https://github.com/MaximilianHertenstein/coder_templates/tree/main/java-intellij#installation-auf-dem-docker-host) |
| Für Klassenarbeiten Rechner, benötigte Programme und Abgabe festlegen. Falls Coder benötigt wird: getrennten Prüfungszugang absichern und aus dem Prüfungsraum abnehmen. | Lehrkraft + Betreiber + Netzwerkadmin | [Klassenarbeiten](OPERATIONS.md#12-klassenarbeiten-ohne-ki) |
| Bei leeren Editorseiten Zeitpunkt sowie Agent-/App-Status erfassen. | Betreiber | [Workspace-Diagnose](tools/README.md#pseudonymisierte-diagnose) |
| IServ meldet `invalid_grant` beim Refresh: Login- und Fehlerzeit vergleichen. | Betreiber + IServ-Admin | [OIDC-Refresh](TROUBLESHOOTING.md#b12-iserv-refresh-invalid_grant) |
| CI-Token vor Ablauf erneuern, zuletzt bekannter Termin: 2027-02-27. | Betreiber | [Deploy-Konto](AGENTEN.md#32-schulserver-deploy-konto) |
| CPU-/RAM-Spielraum je verwendetem Template belegen und eine Obergrenze oder einen Alarm für gleichzeitig laufende Workspaces festlegen (4 GB/2 CPU je Workspace). | Betreiber | [Template-Abnahme](SECURITY.md#abnahme-pro-template) |
| Grafana-Mail an `hert@ghse.de` über IServ-SMTP einrichten. Bis dahin Backup täglich prüfen; Platzreserve und Wiederanlauf nach 03:00 im Blick behalten. | Betreiber | [Monitoring](OPERATIONS.md#6-logs-und-monitoring) |
| DNS-01 nur bei dauerhaft blockierter ACME-Challenge oder ausgeschöpftem Domainbudget klären. | Netzwerkadmin + Domainverwalter | [TLS](SECURITY.md#3-tls-und-sni) |
