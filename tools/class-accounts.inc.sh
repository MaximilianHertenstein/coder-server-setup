#!/usr/bin/env bash
# Gemeinsame Auswahl und Coder-API für die Klassenwerkzeuge.

die() { printf 'Fehler: %s\n' "$*" >&2; exit 1; }
warn() { printf 'Warnung: %s\n' "$*" >&2; }
need_arg() { [ "$#" -ge 2 ] || die "Option $1 braucht einen Wert"; }

: "${CODER_URL:=https://coder.ghse-unterricht.de}"
CODER_URL=${CODER_URL%/}

class_cleanup() {
  if command -v shred > /dev/null; then
    shred -u -- "$TMPDIR"/* 2>/dev/null || true
  fi
  rm -rf -- "$TMPDIR"
}

class_workdir() {
  TMPDIR=$(mktemp -d)
  trap class_cleanup EXIT
  CFG="$TMPDIR/curl.cfg"
  BODY="$TMPDIR/body.json"
}

read_class() {
  local input=$CLASS normalized
  while :; do
    if [ -z "$input" ]; then
      [ -t 0 ] || die "Klasse fehlt (--class) und stdin ist kein Terminal"
      IFS= read -r -p "Klassenname (z. B. 10a): " input || die "Abgebrochen."
    fi
    normalized=$(printf '%s' "$input" | tr '[:upper:]' '[:lower:]' \
      | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    if [ "${#normalized}" -le 24 ] && [[ "$normalized" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
      CLASS=$normalized
      return
    fi
    [ -z "$CLASS" ] || die "Klassenname ist ungültig (a-z, 0-9, Bindestriche; max. 24 Zeichen)"
    warn "Bitte a-z, 0-9 und Bindestriche verwenden (max. 24 Zeichen)."
    input=""
  done
}

class_login() {
  local code
  if [ -z "${CODER_SESSION_TOKEN:-}" ]; then
    [ -t 0 ] || die "CODER_SESSION_TOKEN ist nicht gesetzt und stdin ist kein Terminal"
    IFS= read -rs -p "Owner-Token (Eingabe bleibt unsichtbar): " CODER_SESSION_TOKEN || die "Kein Token eingegeben"
    printf '\n' >&2
  fi
  [ -n "$CODER_SESSION_TOKEN" ] || die "Kein Token eingegeben"
  printf 'header = "Coder-Session-Token: %s"\n' "$CODER_SESSION_TOKEN" > "$CFG"
  unset CODER_SESSION_TOKEN
  code=$(api GET /api/v2/users/me)
  [ "$code" = 200 ] || die "Login am Coder-Server fehlgeschlagen (HTTP $code). CODER_URL und Token prüfen."
  ME=$(jq -er '.id | strings | select(length > 0)' "$BODY") || die "Eigene Konto-ID fehlt"
  jq -e 'any(.roles[]; .name == "owner")' "$BODY" > /dev/null \
    || die "Der Token gehört nicht zu einem Owner-Konto."
}

api() {
  local method=$1 path=$2 data=${3:-} code
  local -a args=()
  if [ -n "$data" ]; then
    args=(-H 'Content-Type: application/json' --data-binary @-)
  fi
  : > "$BODY" || return 1
  # curl kann auch bei abgebrochener Übertragung schon HTTP 200 melden.
  code=$(printf '%s' "$data" | curl -q -sS --max-time 30 -K "$CFG" -X "$method" \
    "${args[@]}" -o "$BODY" -w '%{http_code}' "$CODER_URL$path") || code=000
  if [ "$method" = GET ] && [ "$code" = 200 ]; then
    jq -se 'length == 1 and (.[0] | type == "object")' "$BODY" > /dev/null || code=000
  fi
  printf '%s' "$code"
}

# Ohne Argument: vollständige Klassenliste. Mit Benutzername: genau dieses
# Konto vor dem Passwortwechsel. Schutz prüfen, bevor leere TSV-Felder verloren gehen.
class_targets() {
  jq -r --arg cls "$CLASS" --arg me "$ME" --arg user "${1:-}" '
    if $user != "" then
      if .username == $user then . else error("Falsches Konto in der Antwort") end
    elif (.users | type) == "array" and (.users | length) == .count then
      .users[] | select(.username | test("^" + $cls + "-[0-9]+$"))
    else error("Unvollständige Kontenliste") end
    | .username as $name
    | if (.id | type == "string" and length > 0) and .id != $me
        and .login_type == "password" and (.is_service_account | not)
        and (.roles | type == "array" and all(.[]; .name == "member"))
        and (.email | startswith($name + "@"))
      then [.id, $name, .email] | @tsv
      else error("Kein normales Klassenkonto: " + $name) end
  ' "$BODY"
}
