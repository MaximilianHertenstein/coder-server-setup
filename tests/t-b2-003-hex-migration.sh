#!/bin/bash
# B2-003 / Hex-Migration: Setup-Gate bleibt fail-closed; .env-Werte werden
# per Guards geschuetzt (Newline/NUL, Hex, Vollstaendigkeit).
# Beweist (nur /tmp, kein Docker, keine Produktion):
#  1. Setup-Gate: POSTGRES-Nicht-Hex -> ROT mit woertlichem Reparaturtext
#     (kein Pingpong); GRAFANA_ADMIN_PASSWORD ist vom Hex-Zwang ausgenommen.
#  2. Newline/NUL-Guard und Vollstaendigkeits-Check der .env greifen.
#  3. Das Erstkonto-Passwort geht per stdin an den Container, nicht in docker-argv.
#  4. Die .env traegt kein DOCKER_GID mehr; die GID steht fest in der Compose-Datei.
#  5. setup.conf-Parser: CRLF/Quotes strippen, Domain hart pruefen,
#     Env vor conf.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# ---------- STATIK ----------
if grep -vE '^[[:space:]]*#' "${SETUP}" "${REPO_ROOT}"/scripts/*.sh 2>/dev/null | grep -qF -- 'docker exec -e'; then
  fail "docker exec -e als Kommando vorhanden (inspect-Leak)"
else
  pass "kein docker exec -e in setup oder scripts (kein inspect-Leak)"
fi

if grep -qF -- 'DOCKER_GID=${DOCKER_GID}' "${SETUP}"; then
  fail "Setup schreibt noch DOCKER_GID in die .env (2.7 entfernt)"
else
  pass "Setup schreibt kein DOCKER_GID mehr in die .env"
fi

if grep -qF -- '- "${DOCKER_GID}"' "${SETUP}" && ! grep -qF -- '- "\${DOCKER_GID}"' "${SETUP}"; then
  pass "Compose group_add traegt die GID als Literal (kein .env-Umweg)"
else
  fail "Compose group_add nutzt nicht das GID-Literal"
fi

if grep -q 'read -rs -p "Erstkonto' "${SETUP}"; then
  pass "A4: Erstkonto-Passwort wird per read -rs abgefragt (nicht auf der Kommandozeile)"
else
  fail "A4: read -rs-Prompt fuer das Erstkonto-Passwort fehlt"
fi

if grep -qF -- 'CODER_FIRST_USER_PASSWORD_FILE' "${SETUP}"; then
  pass "A4: nicht-interaktiv per root-only Datei (CODER_FIRST_USER_PASSWORD_FILE)"
else
  fail "CODER_FIRST_USER_PASSWORD_FILE fehlt (nicht-interaktiv nur per argv?)"
fi

if grep -qF -- 'HUMAN_USERS=1' "${SETUP}"; then
  pass "Erstkontosanlage setzt HUMAN_USERS (danach kein 'Noch kein Konto')"
else
  fail "HUMAN_USERS=1 nach der Anlage fehlt (case meldet falsch 'Noch kein Konto')"
fi

# Den echten Setup-Block in einem leeren Arbeitsverzeichnis ausführen.
awk '/^unset POSTGRES_PASSWORD /{f=1} /^# ---- IServ-OIDC/{exit} f' "$SETUP" \
  | sed 's|/opt/coder/|./|g' > "$WORK/env.sh"
[ -s "$WORK/env.sh" ] || exit 1
run_env() {
  POSTGRES_PASSWORD=exportiert GRAFANA_ADMIN_PASSWORD=exportiert bash -euo pipefail -c '
    cd "$1"
    scenario=$2
    source "$3/compose-volumes.sh"
    source "$3/coder-env.sh"
    docker() {
      case "$scenario" in
        error) return 42 ;;
        existing) printf "coder_postgres_data\tcoder\tpostgres_data\n" ;;
        copy) printf "kopie\tcoder\tpostgres_data\n" ;;
        fresh) return 0 ;;
      esac
    }
    chown() { :; }
    source ./env.sh
    ! env | grep -Eq "^(POSTGRES_PASSWORD|GRAFANA_ADMIN_PASSWORD)="
  ' _ "$WORK" "${1:-error}" "$REPO_ROOT/scripts/lib" > "$WORK/env.log" 2>&1
}
for scenario in error existing copy; do
  if run_env "$scenario" || [ -e "$WORK/.env" ]; then
    fail "$scenario: trotz unklarer oder bestehender DB neue Passwörter angelegt"
  else
    pass "$scenario: ohne .env keine neuen Passwörter für mögliche Bestandsdaten"
  fi
done
run_env fresh
cp "$WORK/.env" "$WORK/original"
chmod 644 "$WORK/.env"
if run_env && cmp -s "$WORK/original" "$WORK/.env" && [ "$(stat -c %a "$WORK/.env")" = 600 ]; then
  pass "Erstlauf und Wiederholung: Inhalt bleibt erhalten, Modus 600, keine exportierten Overrides"
else
  fail "Fehler bei der Wiederholung des .env-Blocks"
fi
printf 'POSTGRES_PASSWORD=abcdef\nGRAFANA_ADMIN_PASSWORD=Grafana! 42\nDOCKER_GID=999\n' > "$WORK/.env"
run_env && pass "freies Grafana-Passwort und alte DOCKER_GID zulässig" || fail "gültige .env abgelehnt"
reject_env() {
  if run_env || ! grep -qF "$2" "$WORK/env.log"; then
    fail "$1: falsche oder fehlende Ablehnung"
  else
    pass "$1: .env abgelehnt"
  fi
}
for V in 'Legacy$Pass!23' 'a b' 'a"b' "a'b" 'a$b' 'a`b' '-lead-dash9'; do
  printf 'POSTGRES_PASSWORD=%s\nGRAFANA_ADMIN_PASSWORD=test\n' "$V" > "$WORK/.env"
  reject_env "Postgres mit Sonderzeichen" "nicht-hex. Reparatur: siehe TROUBLESHOOTING.md (A4)"
  if grep -Fq -- "$V" "$WORK/env.log"; then fail "Passwort in der Fehlermeldung"; fi
done
for V in 'abc\ndef' 'abc\000def'; do
  printf 'POSTGRES_PASSWORD=%b\nGRAFANA_ADMIN_PASSWORD=test\n' "$V" > "$WORK/.env"
  reject_env "Mehrzeilig oder NUL" "Newline/NUL"
done
for key in POSTGRES_PASSWORD GRAFANA_ADMIN_PASSWORD; do
  grep -v "^$key=" "$WORK/original" > "$WORK/.env"
  reject_env "$key fehlt" "$key fehlt"
  printf '%s=\n' "$key" >> "$WORK/.env"
  reject_env "$key leer" "$key fehlt"
  grep "^$key=" "$WORK/original" >> "$WORK/.env"
  reject_env "$key doppelt" "doppelt"
done
ln -sf original "$WORK/.env"
reject_env "Symlink" "reguläre Datei"

# ---------- LIVE (Produktionszeilen, Docker stubbed: argv + stdin) ----------
# Extraktion: Zeilenbereich vom Zuweisungs-Anfang bis 2>&1); then – "if " (auch
# mit Einrueckung innert der Retry-Schleife) und "; then" werden entfernt,
# damit der Rest eine auswertbare Zuweisung ist.
STMT_FIRST="$(awk '/FIRST_OUT=\$\(printf/,/2>&1\); then/' "${SETUP}" \
  | sed 's/^[[:space:]]*if FIRST_OUT=/FIRST_OUT=/; s/); then$/)/')"
if [ -z "${STMT_FIRST}" ]; then
  fail "Erstkonto-Produktions-Statement nicht extrahierbar"
else
  pass "Erstkonto-Produktions-Statement extrahierbar"
fi

run_stmt() {
  local argv="${WORK}/$2.argv" stdin="${WORK}/$2.stdin"
  rm -f "${argv}" "${stdin}"
  # shellcheck disable=SC2034  # Variablen werden im eval'd Statement genutzt
  ( CODER_FIRST_USER_PASSWORD="$3";
    CODER_FIRST_USER_EMAIL="max@example.org"
    CODER_FIRST_USER_USERNAME="max"
    docker() { printf '%s\n' "$@" >> "${argv}"; cat > "${stdin}"; }
    eval "$(cat "$1")" )
}
check_argv_clean() {
  local tag="$1"; shift
  local secret
  for secret in "$@"; do
    if grep -F -q -- "${secret}" "${WORK}/${tag}.argv" 2>/dev/null; then
      fail "${tag}: Secret in docker-argv"
      return
    fi
  done
  pass "${tag}: docker-argv secret-frei"
}

GFHEX="abcdef0123456789abcdef0123456789"
run_stmt <(printf '%s\n' "${STMT_FIRST}") "firstuser" "${GFHEX}"
check_argv_clean "firstuser" "${GFHEX}" "${GFHEX:0:8}"
grep -F -q -- "${GFHEX}" "${WORK}/firstuser.stdin" && pass "Erstkonto-Passwort geht per stdin" || fail "Erstkonto-Passwort fehlt in stdin"

# ---------- PARSER (setup.conf CRLF/Quotes, Domain-Guard) -------------------
# Der echte Parser-Block aus setup-coder.sh wird extrahiert und gegen echte
# setup.conf-Fixtures ausgefuehrt: CRLF + umschliessende Quotes muessen
# weg, eine ungueltige Domain muss hart abbrechen, Env gewinnt vor conf.
P_START='if [ -f "${SETUP_DIR}/setup.conf" ]; then'
P_END='# Pin-Regeln: CODER/PROMETHEUS/GRAFANA/NODE_EXPORTER exakt'
P_S="$(grep -nF "${P_START}" "${SETUP}" | cut -d: -f1 || true)"
P_E="$(grep -nF "${P_END}" "${SETUP}" | cut -d: -f1 || true)"
if [ -n "${P_S}" ] && [ -n "${P_E}" ] && [ "${P_S}" -lt "${P_E}" ]; then
  awk -v a="${P_S}" -v b="${P_E}" 'NR>=a && NR<b' "${SETUP}" > "${WORK}/parser.sh"
  pass "Parser-Block extrahierbar (Z.${P_S}-Z.${P_E})"
else
  fail "Parser-Anker fehlen/ungeordnet (${P_S}/${P_E})"
fi
bash -n "${WORK}/parser.sh" && pass "Parser-Block syntaktisch gueltig" || fail "Parser-Syntax"

run_parser() {  # $1=conf (leer = keine Datei) $2=erwarteter rc; Env DOMAIN optional als $3; Env ACME_EMAIL als $4
  local d="${WORK}/pconf" rc=0 out="" envarg=(env)
  rm -rf "${d}"; mkdir -p "${d}"
  [ -n "$1" ] && printf '%s' "$1" > "${d}/setup.conf"
  [ "$#" -ge 3 ] && envarg=(env "DOMAIN_CODER=$3")
  [ "$#" -ge 4 ] && envarg+=("ACME_EMAIL=$4")
  out=$("${envarg[@]}" SETUP_DIR="${d}" bash -c \
    'set -euo pipefail; . "$0"; printf "D=%s|E=%s|I=%s\n" "${DOMAIN_CODER}" "${ACME_EMAIL}" "${FAIL2BAN_IGNORE_IP:-}"' \
    "${WORK}/parser.sh" 2>&1) || rc=$?
  RC="${rc}"; OUT="${out}"
}

# (a) CRLF + doppelte/single Quotes + Kommentar + unbekannter Schluessel:
# Werte kommen sauber an, Lauf geht weiter.
run_parser $'DOMAIN_CODER="coder.beispiel.de"\r\nACME_EMAIL=\'ops@beispiel.de\'\r\nFAIL2BAN_IGNORE_IP=192.168.7.1\r\n# Kommentar\r\nUNBEKANNT=x\r\n' 0
[ "${RC}" -eq 0 ] && pass "Parser: CRLF/Quotes-Conf wird gelesen" || fail "Parser: rc=${RC} (erwartet 0)"
[ "${OUT}" = "D=coder.beispiel.de|E=ops@beispiel.de|I=192.168.7.1" ] \
  && pass "Parser: CR und Quotes strippen, Wert exakt" \
  || fail "Parser: Ausgabe=${OUT}"

# (b) Grossbuchstaben in der Domain -> harter Abbruch mit Klartext.
run_parser $'DOMAIN_CODER=Coder.Beispiel.de\r\n' 1
[ "${RC}" -eq 1 ] && pass "Parser: ungueltige Domain -> Exit 1" || fail "Parser: rc=${RC} (erwartet 1)"
case "${OUT}" in *"keine gültige Domain"*) pass "Parser: Klartext zur Domain" ;; *) fail "Parser: Domain-Fehlertext fehlt (${OUT})" ;; esac

# (c) Leerzeichen in der Domain -> ebenfalls hart abbrechen.
run_parser $'DOMAIN_CODER=coder beispiel.de\r\n' 1
[ "${RC}" -eq 1 ] && pass "Parser: Domain mit Leerzeichen -> Exit 1" || fail "Parser: rc=${RC} (erwartet 1)"

# (d) Umgebungsvariable gewinnt vor setup.conf. ACME_EMAIL steht in der
# Conf, weil es ohne Wert hart abbricht (A4, s. unten).
run_parser $'DOMAIN_CODER=from-conf.example.de\r\nACME_EMAIL=conf@beispiel.de\r\n' 0 from-env.example.de
case "${OUT}" in D=from-env.example.de\|*) pass "Parser: Env gewinnt vor conf" ;; *) fail "Parser: Env-Vorrang fehlt (${OUT})" ;; esac

# (e) ACME_EMAIL ohne Wert: harter Abbruch mit Klartext (A4: kein im Repo
# hinterlegter Personen-Default mehr, Preflight vor jeder Serveränderung).
run_parser "" 1
[ "${RC}" -eq 1 ] && pass "Parser: ACME_EMAIL ohne Wert -> rc 1" || fail "Parser: ACME-Pflicht rc=${RC} (erwartet 1)"
case "${OUT}" in *"ACME_EMAIL ist nicht gesetzt"*) pass "Parser: ACME-Pflicht mit Klartext" ;; *) fail "Parser: ACME-Fehlertext fehlt (${OUT})" ;; esac

# (e2) ungueltige ACME-Adresse -> ebenfalls harter Abbruch.
run_parser $'ACME_EMAIL=ohne-klammer-beispiel.de\r\n' 1
case "${OUT}" in *"keine gültige E-Mail-Adresse"*) pass "Parser: ACME-Format-Fehlertext" ;; *) fail "Parser: ACME-Format-Text fehlt (${OUT})" ;; esac

# (f) keine setup.conf, ACME aus der Umgebung -> Default-Domain greift.
run_parser "" 0 "" ops@beispiel.de
case "${OUT}" in D=coder.ghse-unterricht.de\|E=ops@beispiel.de\|*) pass "Parser: Default-Domain ohne conf (ACME aus Env)" ;; *) fail "Parser: Default fehlt (${OUT})" ;; esac

# A4: im Setup darf kein Personen-Default für ACME_EMAIL mehr stehen.
grep -qF 'hert@ghse.de' "${SETUP}" \
  && fail "ACME-Default (hert@ghse.de) steht noch im Setup" \
  || pass "kein ACME-Personen-Default im Setup"

if [ "${FAIL}" = "0" ]; then
  echo "B2-003: ALLE PRUEFUNGEN BESTANDEN"
else
  echo "B2-003: FEHLGESCHLAGEN"
fi
exit "${FAIL}"
