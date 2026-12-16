#!/bin/bash
# Nur der Wartungsschlüssel wird benutzt, nie die Coder-CLI-Sitzung.
set -euo pipefail
umask 077
die() { echo "Fehler: $*" >&2; exit 1; }
dir="${XDG_CONFIG_HOME:-$HOME/.config}/coder-maintenance"
base="${MAINTENANCE_URL:-https://coder.ghse-unterricht.de}"
[[ "$base" =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?$ ]] || die "MAINTENANCE_URL muss ein HTTPS-Ursprung sein"
host=${base#https://}
case "${1:-}" in
  keygen)
    [ "$#" = 2 ] && [[ "$2" =~ ^(read|write)$ ]] || die "keygen read oder keygen write"
    mkdir -p "$dir"
    file="$dir/$host-$2.token"
    if [ ! -e "$file" ]; then
      key=$(openssl rand -hex 32)
      (set -o noclobber; printf '%s' "$key" > "$file")
    fi
    ;;
  health|templates|workspaces)
    [ "$#" = 1 ] || die "keine zusätzlichen Parameter"
    method=GET
    path=$1
    file="$dir/$host-read.token"
    ;;
  start|stop|update)
    [ "$#" = 3 ] && [[ "$2" =~ ^WS-[0-9a-f]{20}$ && "$3" =~ ^[0-9a-f]{20}$ ]] \
      || die "$1 erwartet WS-ID und Revision aus workspaces"
    method=POST
    path="workspaces/$2/$3/$1"
    file="$dir/$host-write.token"
    ;;
  *) die "Aufruf: $0 keygen read|write | health | templates | workspaces | start|stop|update WS-ID REVISION" ;;
esac
[ -f "$file" ] && [ ! -L "$file" ] && [ "$(stat -c '%a:%u' "$file")" = "600:$EUID" ] \
  || die "Wartungsschlüssel fehlt oder Dateirechte falsch (600): $file"
key=$(<"$file")
[[ "$key" =~ ^[0-9a-f]{64}$ ]] && [ "$(stat -c %s "$file")" = 64 ] || die "ungültige Schlüsseldatei"
if [ "$1" = keygen ]; then
  printf '%s' "$key" | sha256sum | cut -d' ' -f1
  exit 0
fi
if ! result=$(printf 'Authorization: Bearer %s\n' "$key" |
    curl -q -fsS --max-time 50 -X "$method" -H @- "$base/maintenance/v1/$path"); then
  [ "$method" = GET ] || echo "Auftrag nicht bestätigt. Vor einer Wiederholung workspaces prüfen." >&2
  exit 1
fi
jq -e . <<< "$result"
