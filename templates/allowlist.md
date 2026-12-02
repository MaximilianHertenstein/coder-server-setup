# Template-Allowlist

Workspace-Konten sind nicht vertrauenswürdig. Der Docker-Socket im
Coder-Dienst ist host-root-äquivalent. Die folgenden Grenzen gelten
dauerhaft für Unterrichts-Templates.

## Verboten im Workspace

- Docker-Socket, auch `:ro`; sensible Host-Mounts wie `/`, `/etc`, `/root`
  und `/opt/coder`.
- `privileged`, zusätzliche Host-Capabilities wie `SYS_ADMIN`/`NET_ADMIN`,
  `pid: host`, `network_mode: host`, `ipc: host`. Ein dokumentierter
  Host-Netz-Workaround beim **Image-Build** ist kein Host-Netz für den
  laufenden Workspace.
- Gemeinsames Netz mit Stack-PostgreSQL. Geräte oder GPU nur mit
  dokumentiertem Unterrichtsgrund.

Erlaubt: eigene Bridge-Netze und Workspace-Volumes. CPU- und RAM-Limits
sind Pflicht; die Werte stehen in der jeweiligen `main.tf`.

## Abnahme pro Template

1. Mounts, Capabilities, Netz und Limits im Template prüfen.
2. Im gestarteten Workspace prüfen: kein Docker-Socket, keine fremden
   Container und kein Zugriff auf `postgres:5432`.
3. Unterrichtsbeispiel mit repräsentativer Last ausführen
   und zeigen, dass CPU und RAM reichen.
4. Template-Version, Prüfer, Datum und Ergebnis festhalten.
