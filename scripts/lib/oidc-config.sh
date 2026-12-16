#!/usr/bin/env bash
# shellcheck disable=SC2034  # Globals (OIDC_*) werden vom Aufrufer gelesen.
# IServ-OIDC-Konfiguration für setup-coder.sh.
#
# Diese Datei wird gesourct und definiert nur Funktionen. Sie gibt niemals
# Secret-Werte aus und schreibt selbst keine Dateien außer der Vorlage in
# oidc_ensure_file().
#
# Quelle: /opt/coder/oidc.env (root:root, 0600) – wird nie überschrieben.
# Bei aktivem OIDC bindet Compose genau diese Datei als env_file ein.

oidc_is_ipv4() {
  local ip=$1 a b c d o
  case "$ip" in
    *[!0-9.]*|'') return 1 ;;
  esac
  IFS=. read -r a b c d <<< "$ip"
  [ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ -n "$d" ] || return 1
  for o in "$a" "$b" "$c" "$d"; do
    [ "$o" -ge 0 ] 2> /dev/null && [ "$o" -le 255 ] 2> /dev/null || return 1
  done
  return 0
}

# Datei als Daten lesen, nie als Shell-Code. Fehler nennen nur Zeile und Schlüssel.
oidc_read_config() {
  local file=$1 line key value lineno=0
  local -n config=$2
  if [ ! -f "$file" ]; then
    OIDC_ERROR="OIDC-Konfigurationsdatei fehlt: $file"
    return 1
  fi
  if [ ! -r "$file" ]; then
    OIDC_ERROR="OIDC-Konfigurationsdatei ist nicht lesbar: $file"
    return 1
  fi
  if [ "$(LC_ALL=C tr -d -c '\000' < "$file" | wc -c)" -ne 0 ]; then
    OIDC_ERROR="OIDC-Konfigurationsdatei enthält NUL-Bytes."
    return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    if [[ ! "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
      OIDC_ERROR="Zeile $lineno: erwartet KEY=VALUE."
      return 1
    fi
    key=${BASH_REMATCH[1]}
    value=${BASH_REMATCH[2]}
    case "$key" in
      OIDC_ENABLED|OIDC_INTERNAL_HOST|CODER_OIDC_ISSUER_URL|CODER_OIDC_CLIENT_ID|\
      CODER_OIDC_CLIENT_SECRET|CODER_OIDC_SCOPES|CODER_OIDC_SIGN_IN_TEXT|\
      CODER_OIDC_USERNAME_FIELD|CODER_OIDC_NAME_FIELD|CODER_OIDC_EMAIL_FIELD|\
      CODER_OIDC_IGNORE_EMAIL_VERIFIED|CODER_OIDC_ALLOW_SIGNUPS) ;;
      *) OIDC_ERROR="Zeile $lineno: nicht unterstützte Option: $key"; return 1 ;;
    esac
    if [[ -v config[$key] ]]; then
      OIDC_ERROR="Zeile $lineno: doppelte Option: $key"
      return 1
    fi
    value=${value%"${value##*[![:space:]]}"}
    case "$value" in
      \"*\"|\'*\') value=${value:1:-1} ;;
    esac
    config[$key]=$value
  done < "$file" || return 1
}

# Liest und prüft die Werte. Setzt bei Erfolg OIDC_ACTIVE=0/1 und die
# OIDC_*-Variablen; bei Fehlern OIDC_ERROR (ohne Werte) und Rückgabe 1.
oidc_load_config() {
  local -A values=()
  local mode issuer client_id client_secret

  OIDC_ACTIVE=0
  OIDC_MODE=auto
  OIDC_INTERNAL_HOST=""
  OIDC_ISSUER_URL=""
  OIDC_CLIENT_ID=""
  OIDC_CLIENT_SECRET=""
  OIDC_SCOPES="openid,profile,email"
  OIDC_SIGN_IN_TEXT="Mit IServ anmelden"
  OIDC_USERNAME_FIELD="preferred_username"
  OIDC_NAME_FIELD="name"
  OIDC_EMAIL_FIELD="email"
  OIDC_IGNORE_EMAIL_VERIFIED="false"
  OIDC_ALLOW_SIGNUPS="true"
  OIDC_ERROR=""

  oidc_read_config "$1" values || return 1

  mode=${values[OIDC_ENABLED]:-auto}
  issuer=${values[CODER_OIDC_ISSUER_URL]:-}
  client_id=${values[CODER_OIDC_CLIENT_ID]:-}
  client_secret=${values[CODER_OIDC_CLIENT_SECRET]:-}
  OIDC_INTERNAL_HOST=${values[OIDC_INTERNAL_HOST]:-}
  if [ -n "$OIDC_INTERNAL_HOST" ] && ! oidc_is_ipv4 "$OIDC_INTERNAL_HOST"; then
    OIDC_ERROR="OIDC_INTERNAL_HOST muss eine IPv4-Adresse sein (z. B. 10.0.0.1)."
    return 1
  fi

  case "${mode,,}" in
    auto)
      if [ -n "$client_id" ] && [ -n "$client_secret" ]; then
        OIDC_ACTIVE=1
      elif [ -n "$client_id$client_secret" ]; then
        OIDC_ERROR="OIDC_ENABLED=auto: Client-ID und Secret müssen gemeinsam gesetzt oder leer sein."
        return 1
      fi
      ;;
    true|yes|on|1)
      OIDC_MODE=true
      OIDC_ACTIVE=1
      ;;
    false|no|off|0)
      OIDC_MODE=false
      OIDC_ACTIVE=0
      ;;
    *)
      OIDC_ERROR="OIDC_ENABLED muss auto, true oder false sein."
      return 1
      ;;
  esac

  if [ "$OIDC_ACTIVE" -eq 0 ]; then
    return 0
  fi

  [ -n "$issuer" ] || { OIDC_ERROR="CODER_OIDC_ISSUER_URL fehlt."; return 1; }
  [ -n "$client_id" ] || { OIDC_ERROR="CODER_OIDC_CLIENT_ID fehlt."; return 1; }
  [ -n "$client_secret" ] || { OIDC_ERROR="CODER_OIDC_CLIENT_SECRET fehlt."; return 1; }
  case "$issuer" in
    https://*) ;;
    *) OIDC_ERROR="CODER_OIDC_ISSUER_URL muss mit https:// beginnen."; return 1 ;;
  esac
  case "$issuer" in
    */) OIDC_ERROR="CODER_OIDC_ISSUER_URL ohne abschließenden Schrägstrich eintragen."; return 1 ;;
  esac
  case "$issuer" in
    *[[:space:]]*) OIDC_ERROR="CODER_OIDC_ISSUER_URL darf keine Leerzeichen enthalten."; return 1 ;;
  esac

  if [ "${values[CODER_OIDC_SCOPES]:-$OIDC_SCOPES}" != "$OIDC_SCOPES" ]; then
    OIDC_ERROR="CODER_OIDC_SCOPES muss exakt 'openid,profile,email' sein."
    return 1
  fi

  local claim
  for claim in CODER_OIDC_USERNAME_FIELD CODER_OIDC_NAME_FIELD CODER_OIDC_EMAIL_FIELD; do
    if [[ ! "${values[$claim]:-}" =~ ^[A-Za-z0-9_.:-]*$ ]]; then
      OIDC_ERROR="$claim muss ein gültiger Claim-Name sein."
      return 1
    fi
  done
  local ignore_verified=${values[CODER_OIDC_IGNORE_EMAIL_VERIFIED]:-false}
  if [ "${ignore_verified,,}" != false ]; then
    OIDC_ERROR="CODER_OIDC_IGNORE_EMAIL_VERIFIED muss false bleiben (E-Mail-Verifizierung erzwingen)."
    return 1
  fi

  local allow_signups=${values[CODER_OIDC_ALLOW_SIGNUPS]:-true}
  case "${allow_signups,,}" in
    true|false) OIDC_ALLOW_SIGNUPS=${allow_signups,,} ;;
    *) OIDC_ERROR="CODER_OIDC_ALLOW_SIGNUPS muss true oder false sein."; return 1 ;;
  esac

  case "$issuer$client_id$client_secret${values[CODER_OIDC_SIGN_IN_TEXT]:-}" in
    *"'"*)
      OIDC_ERROR="OIDC-Werte dürfen kein einfaches Anführungszeichen enthalten."
      return 1
      ;;
  esac

  OIDC_ISSUER_URL=$issuer
  OIDC_CLIENT_ID=$client_id
  OIDC_CLIENT_SECRET=$client_secret
  OIDC_SIGN_IN_TEXT=${values[CODER_OIDC_SIGN_IN_TEXT]:-$OIDC_SIGN_IN_TEXT}
  OIDC_USERNAME_FIELD=${values[CODER_OIDC_USERNAME_FIELD]:-$OIDC_USERNAME_FIELD}
  OIDC_NAME_FIELD=${values[CODER_OIDC_NAME_FIELD]:-$OIDC_NAME_FIELD}
  OIDC_EMAIL_FIELD=${values[CODER_OIDC_EMAIL_FIELD]:-$OIDC_EMAIL_FIELD}
  return 0
}

# Compose-YAML für den coder-Service; leer, solange OIDC aus ist.
oidc_compose_block() {
  local env_file=$1
  [ "${OIDC_ACTIVE:-0}" -eq 1 ] || return 0
  printf '    env_file:\n      - %s' "$env_file"
}

oidc_ensure_file() {
  local file=$1 tmp
  OIDC_ERROR=""

  if [ -L "$file" ]; then
    OIDC_ERROR="$file ist ein symbolischer Link; erwartet wird eine reguläre Datei."
    return 1
  fi
  if [ -e "$file" ] && [ ! -f "$file" ]; then
    OIDC_ERROR="$file ist keine reguläre Datei."
    return 1
  fi

  if [ ! -e "$file" ]; then
    tmp=$(mktemp "${file}.tmp.XXXXXX") || {
      OIDC_ERROR="Temporäre Datei für $file konnte nicht angelegt werden."
      return 1
    }
    if ! cat > "$tmp" <<'OIDC_TEMPLATE'
# IServ-OIDC für Coder – diese Datei wird von setup-coder.sh gelesen,
# aber niemals überschrieben. Rechte: root:root, 0600.
#
# OIDC_ENABLED=auto: aktiv, sobald CODER_OIDC_CLIENT_ID und
# CODER_OIDC_CLIENT_SECRET gesetzt sind.
# OIDC_ENABLED=false: aus, auch wenn Zugangsdaten gesetzt sind.
# OIDC_ENABLED=true:  an; Client-ID und Secret sind dann Pflicht.
OIDC_ENABLED=auto
CODER_OIDC_ISSUER_URL='https://ghse.de'
CODER_OIDC_CLIENT_ID=''
CODER_OIDC_CLIENT_SECRET=''

# Optional: interner Endpunkt des Issuers, falls die Schul-DNS ghse.de
# nach RFC1918 auflöst (im Schulnetz: 10.0.0.1). Die Egress-Sperre lässt
# dann nur das Compose-Netz zu diesem Host auf 443 durch.
# OIDC_INTERNAL_HOST=10.0.0.1

# Auf die IServ-Discovery abgestimmt. Keine zusätzlichen Scopes:
CODER_OIDC_SCOPES='openid,profile,email'
CODER_OIDC_SIGN_IN_TEXT='Mit IServ anmelden'
CODER_OIDC_USERNAME_FIELD='preferred_username'
CODER_OIDC_NAME_FIELD='name'
CODER_OIDC_EMAIL_FIELD='email'
CODER_OIDC_IGNORE_EMAIL_VERIFIED='false'
CODER_OIDC_ALLOW_SIGNUPS='true'

# Keine Domain-Einschränkung: CODER_OIDC_EMAIL_DOMAIN bleibt ungesetzt.
# Keine Gruppen-/Rollensynchronisierung: CODER_OIDC_GROUP_FIELD bleibt ungesetzt.
OIDC_TEMPLATE
    then
      rm -f "$tmp" 2> /dev/null || true
      OIDC_ERROR="Vorlage für $file konnte nicht geschrieben werden."
      return 1
    fi
    if ! chmod 600 "$tmp"; then
      rm -f "$tmp" 2> /dev/null || true
      OIDC_ERROR="Rechte von $file konnten nicht gesetzt werden."
      return 1
    fi
    if [ "$(id -u)" -eq 0 ] && ! chown root:root "$tmp"; then
      rm -f "$tmp" 2> /dev/null || true
      OIDC_ERROR="Eigentümer von $file konnte nicht gesetzt werden."
      return 1
    fi
    if ! mv -f "$tmp" "$file"; then
      rm -f "$tmp" 2> /dev/null || true
      OIDC_ERROR="$file konnte nicht angelegt werden."
      return 1
    fi
  fi

  if ! chmod 600 "$file"; then
    OIDC_ERROR="Rechte von $file konnten nicht auf 600 gesetzt werden."
    return 1
  fi
  if [ "$(id -u)" -eq 0 ] && ! chown root:root "$file"; then
    OIDC_ERROR="Eigentümer von $file konnte nicht auf root:root gesetzt werden."
    return 1
  fi
  return 0
}
