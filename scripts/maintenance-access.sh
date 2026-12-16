#!/bin/bash
# Nur auf dem Coder-Host. Argumente sind SHA-256-Prüfsummen, keine Tokens.
set -euo pipefail
umask 077
die() { echo "Fehler: $*" >&2; exit 1; }
[ "$EUID" = 0 ] || die "als root auf dem Coder-Host ausführen"
cd /etc/coder-maintenance
exec 8>>/opt/coder/.maintenance.lock
flock -w 30 8 || die "Wartung läuft bereits"
file=config.token
tmp=$(mktemp .config.XXXXXXXX)
trap 'rm -f -- "$tmp"' EXIT
case "${1:-}" in
  configure|grant)
    [ "$#" = 2 ] && [[ "$2" =~ ^[0-9a-f]{64}$ ]] || die "genau eine SHA-256-Prüfsumme angeben"
    ;;
  revoke|disable) [ "$#" = 1 ] || die "kein weiteres Argument erwartet" ;;
  *) die "Aufruf: $0 configure LESEHASH | grant SCHREIBHASH | revoke | disable" ;;
esac
case "$1" in
  configure)
    IFS= read -rs -p "Eingeschränkter Coder-Token (unsichtbar): " token || die "Eingabe abgebrochen"
    printf '\n' >&2
    [[ "$token" =~ ^[a-zA-Z0-9_-]+$ ]] || die "ungültiger Coder-Token"
    printf '%s' "$token" | jq -Rs --arg read "$2" '{upstream:.,read:$read}' > "$tmp"
    unset token
    ;;
  grant)
    jq -e --arg write "$2" '
      select(.read != $write and .read and .upstream)
      | .write = $write | .until = (now | floor) + 3600' "$file" > "$tmp" \
      || die "zuerst configure ausführen und einen separaten Schreibschlüssel verwenden"
    ;;
  revoke) jq -e 'del(.write,.until)' "$file" > "$tmp" ;;
  disable) rm -f -- "$file" ;;
esac
if [ "$1" != disable ]; then
  [ -s "$tmp" ] || die "unvollständige Konfiguration"
  mv -fT "$tmp" "$file"
fi
# systemd stellt die Credentials bei jedem Start neu bereit.
systemctl stop coder-maintenance.service
logger -t coder-maintenance -- "access: $1"
echo "Wartungszugang: $1 erfolgreich."
