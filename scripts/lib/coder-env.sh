#!/bin/bash
# Setup und Backup prüfen dieselben Pflichtwerte, ohne die Datei auszuführen.
check_coder_env() {
  local file=$1 key bytes
  if [ ! -f "$file" ] || [ -L "$file" ]; then
    echo "Fehler: .env muss eine reguläre Datei sein, kein Link." >&2
    return 1
  fi
  bytes=$(LC_ALL=C tr -dc '\000' < "$file" | wc -c) || return 1
  if [ "$bytes" -ne 0 ] || grep -qvE '^[A-Za-z_][A-Za-z0-9_]*=|^#|^$' "$file"; then
    echo "Fehler: .env enthält Newline/NUL oder eine ungültige Zeile. Ein Wert je Schlüssel und Zeile." >&2
    return 1
  fi
  for key in POSTGRES_PASSWORD GRAFANA_ADMIN_PASSWORD; do
    if [ "$(grep -c "^${key}=" "$file" || true)" != 1 ] \
      || ! grep -qE "^${key}=[^[:space:]]+" "$file"; then
      echo "Fehler: .env: ${key} fehlt, ist leer oder doppelt. Vorhandene Werte behalten und Datei korrigieren." >&2
      return 1
    fi
  done
  # Nur das Postgres-Passwort wird direkt in die Verbindungs-URL eingesetzt.
  if ! grep -qE '^POSTGRES_PASSWORD=[0-9a-f]+$' "$file"; then
    echo "Fehler: .env: POSTGRES_PASSWORD ist nicht-hex. Reparatur: siehe TROUBLESHOOTING.md (A4)." >&2
    return 1
  fi
}
