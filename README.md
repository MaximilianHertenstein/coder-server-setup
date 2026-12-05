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
| Daten zurückspielen willst | [Restore](RESTORE.md) |
| eine Fehlermeldung suchst | [Fehlerbilder](TROUBLESHOOTING.md) |
| SSH, TLS, Firewall oder Workspace-Isolation änderst | [Sicherheitsregeln](SECURITY.md), [Template-Allowlist](templates/allowlist.md) |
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

Prüfstand 2026-12-02: 15 Testdateien, 482 lokale und 479 Hetzner-`PASS`,
jeweils 0 `FAIL`; drei Ausführungsprüfungen entfallen als root. Die
Integration umfasste zwei Setup-Läufe, parallele Backups und einen
PostgreSQL-18-Import mit Datenprobe `1`. Die lokale Korrekturfassung wartet
auf Freigabe; der Prüfstand beschreibt keinen Produktionsrollout.

## Offene Punkte – wer macht was

| Aufgabe | Wer | Anleitung |
|---|---|---|
| Proxmox-Backup um 02:00 auf anderem Storage/Host einrichten. Workspace-Volumes einbeziehen und den Restore samt VM-Boot, Login und Wiederherstellungszeit prüfen. Restore/Reset unter Last separat auf dem Testhost proben. | Betreiber | [Restore](RESTORE.md) |
| Verschlüsselten monatlichen Offsite-Pull für Datenbank und `.env` einrichten. | Betreiber | [Backup](OPERATIONS.md#8-backup) |
| Echte Workspace-App vom Schulnetz aus öffnen: Wildcard-DNS, Zertifikat, Agent und Hairpin prüfen. Labels und Volumes für eine Reset-Probe inventarisieren. | Betreiber | [Abnahme](OPERATIONS.md#erstkonto-und-abnahme), [Reset](OPERATIONS.md#komplett-reset) |
| Container-DNS mit Schul-Resolvern reparieren, danach Template-Workarounds entfernen. | Betreiber | [Docker-DNS](TROUBLESHOOTING.md#b7-workspace-agent-app-502404-oder-leerer-editor) |
| AI-Gateway-Einstellung ausrollen. Coder-only-Vorbereitung für Python und Java abnehmen, danach die anderen Templates umstellen und die Nutzung alter Versionen einschließlich der Archive unterbinden. | Betreiber + Netzwerkadmin | [Netzlose Workspaces](OPERATIONS.md#13-unterrichts-workspaces-ohne-internetzugang) |
| Paket-Proxy (PyPI, Maven) mit dem Setup ausrollen und im Schulnetz abnehmen: `pip install`, `mvn` ohne `-o`, fremde Ziele 403. Vor dem Template-Push `tools/check-workspace-connectivity.sh` laufen lassen. | Betreiber | [Netzlose Workspaces](OPERATIONS.md#13-unterrichts-workspaces-ohne-internetzugang) |
| Für Klassenarbeiten Rechner, benötigte Programme und Abgabe festlegen. Falls Coder benötigt wird: getrennten Prüfungszugang absichern und aus dem Prüfungsraum abnehmen. | Lehrkraft + Betreiber + Netzwerkadmin | [Klassenarbeiten](OPERATIONS.md#12-klassenarbeiten-ohne-ki) |
| Bei leeren Editorseiten Zeitpunkt sowie Agent-/App-Status erfassen. | Betreiber | [Workspace-Diagnose](tools/README.md#pseudonymisierte-diagnose) |
| IServ meldet `invalid_grant` beim Refresh: Login- und Fehlerzeit vergleichen. | Betreiber + IServ-Admin | [OIDC-Refresh](TROUBLESHOOTING.md#b12-iserv-refresh-invalid_grant) |
| CI-Token vor Ablauf erneuern, zuletzt bekannter Termin: 2027-02-27. | Betreiber | [Deploy-Konto](AGENTEN.md#32-schulserver-deploy-konto) |
| Neue Template-Versionen freigeben und über die CI aktivieren. Dann je verwendetem Template zunächst einen gestoppten Workspace aktualisieren und einzeln starten. | Betreiber | [Arbeitsablauf für Template-Updates](tools/README.md#workspaces-auf-eine-neue-template-version-heben) |
| CPU-/RAM-Spielraum je verwendetem Template am Beispiel belegen. | Betreiber | [Template-Abnahme](templates/allowlist.md#abnahme-pro-template) |
| Grafana-Mail an `hert@ghse.de` über IServ-SMTP einrichten. Bis dahin Backup täglich prüfen; Platzreserve und Wiederanlauf nach 03:00 im Blick behalten. | Betreiber | [Monitoring](OPERATIONS.md#6-logs-und-monitoring) |
| DNS-01 nur bei dauerhaft blockierter ACME-Challenge oder ausgeschöpftem Domainbudget klären. | Netzwerkadmin + Domainverwalter | [TLS](SECURITY.md#3-tls-und-sni) |
