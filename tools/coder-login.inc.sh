#!/usr/bin/env bash
# Die Linux-CLI liest „session“ auch bei abweichender CODER_URL.
# Vor dem ersten CLI- oder API-Aufruf Ziel und Sitzung zusammen auswählen.
load_coder_login() {
  local cfg="${CODER_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/coderv2}" saved
  CODER_URL="${CODER_URL:-}"
  [ "$CODER_URL" != / ] || die "Ungültige CODER_URL"
  CODER_URL="${CODER_URL%/}"
  if [ -z "${CODER_SESSION_TOKEN:-}" ]; then
    [ -r "$cfg/url" ] && [ -r "$cfg/session" ] \
      || die "kein Token für dieses Ziel (coder login oder CODER_URL und CODER_SESSION_TOKEN setzen)"
    saved=$(<"$cfg/url")
    # Der CLI-Login kann einen UI-Pfad wie /templates enthalten.
    [[ "$saved" =~ ^(https?://[^/?#[:space:]]+) ]] || die "Ungültige URL im CLI-Login"
    saved="${BASH_REMATCH[1]}"
    [ -z "$CODER_URL" ] || [ "$CODER_URL" = "$saved" ] \
      || die "CODER_URL weicht vom CLI-Login ab. Passendes CODER_CONFIG_DIR oder CODER_SESSION_TOKEN setzen."
    CODER_URL="$saved"
    CODER_SESSION_TOKEN=$(<"$cfg/session")
  fi
  [[ "$CODER_URL" =~ ^https?://([a-zA-Z0-9._-]+|\[[0-9a-fA-F:]+\])(:[0-9]+)?$ ]] \
    || die "CODER_URL als http(s)://Host[:Port] angeben"
  [[ "$CODER_SESSION_TOKEN" =~ ^[^[:space:]]+$ ]] || die "Token ist leer oder enthält Leerzeichen"
  export CODER_URL CODER_SESSION_TOKEN
}

use_curl_session() {
  printf 'Coder-Session-Token: %s\n' "$CODER_SESSION_TOKEN" > "$WORK/session.header"
  unset CODER_SESSION_TOKEN
}

api() {
  curl -q -fsS --max-time 30 -H "@$WORK/session.header" "$@"
}
