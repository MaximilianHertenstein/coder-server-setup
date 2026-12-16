#!/bin/bash
# T-B2-011: Workspace-Egress-Sperre (scripts/workspace-egress.sh) mit
# Fake-iptables, ohne Root und ohne Produktion:
#   - frisch: DOCKER-USER anlegen, 10.0.0.0/8 + 192.168.0.0/16 DROP und
#     davor die RETURN-Regel für Rückverkehr (ESTABLISHED,RELATED)
#   - zweiter Lauf: idempotent (keine doppelte Regel, kein zweites -I)
#   - vorhandene Kette / halb gefuellte Kette: nur die fehlende Regel rein
#   - RETURN-Regel wird auf Position 1 gehalten, auch wenn sie weiter unten
#     steht (Altbestand) – sonst waeren 80/443 aus 10/8 unerreichbar
#   - 172.16.0.0/12 (Docker-eigene Netze) wird NICHT gesperrt, keine
#     hart kodierte Schulnetz-IP
#   - statisch: systemd-Unit im Setup (After=docker.service, ExecStart auf
#     das deployte Skript), enable+restart im Setup, Check-Schleife da
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"
SCRIPT="${REPO_ROOT}/scripts/workspace-egress.sh"

RETURN_RULE='-m conntrack --ctstate RELATED,ESTABLISHED -j RETURN'
DROP10='-d 10.0.0.0/8 -j DROP'
DROP192='-d 192.168.0.0/16 -j DROP'

[ -f "${SCRIPT}" ] && pass "Skript existiert" || fail "Skript fehlt: ${SCRIPT}"
bash -n "${SCRIPT}" && pass "Skript syntaktisch gueltig" || fail "Skript-Syntax"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
BIN="${WORK}/bin"
ST="${WORK}/state"
CALLS="${WORK}/calls"
mkdir -p "${BIN}" "${ST}"

# --- Fake-iptables ----------------------------------------------------------
cat > "${BIN}/iptables" <<'FAKE'
#!/usr/bin/env bash
# Unterstuetzt genau die Aufrufe des Egress-Skripts: -N, -C, -I, -D, -S.
st="${FAKE_IPT_STATE:?FAKE_IPT_STATE fehlt}"
mkdir -p "${st}"
if [ -n "${FAKE_IPT_CALLS:-}" ]; then
  printf '%s\n' "${*}" >> "${FAKE_IPT_CALLS}"
fi
cmd="${1:-}"
shift || true
chain="${1:-}"
case "${cmd}" in
  -N)
    [ -f "${st}/${chain}" ] && exit 1
    : > "${st}/${chain}"
    ;;
  -S)
    [ -f "${st}/${chain}" ] || exit 1
    printf '%s\n' "-N ${chain}"
    while IFS= read -r rule; do
      [ -n "${rule}" ] || continue
      printf '%s\n' "-A ${chain} ${rule/-p tcp --dport/-p tcp -m tcp --dport}"
    done < "${st}/${chain}"
    ;;
  -C)
    shift || true
    [ -f "${st}/${chain}" ] || exit 1
    grep -Fxq -- "$*" "${st}/${chain}"
    ;;
  -I)
    shift || true
    pos="${1:-}"
    if [[ "${pos}" =~ ^[0-9]+$ ]]; then
      shift
    else
      pos=1
    fi
    rule="$*"
    [ -f "${st}/${chain}" ] || exit 1
    mapfile -t _lines < "${st}/${chain}"
    : > "${st}/${chain}.n"
    _i=0
    while [ "${_i}" -lt "${#_lines[@]}" ]; do
      if [ $((_i + 1)) -eq "${pos}" ]; then
        printf '%s\n' "${rule}" >> "${st}/${chain}.n"
      fi
      printf '%s\n' "${_lines[_i]}" >> "${st}/${chain}.n"
      _i=$((_i + 1))
    done
    if [ "${pos}" -gt "${#_lines[@]}" ]; then
      printf '%s\n' "${rule}" >> "${st}/${chain}.n"
    fi
    mv "${st}/${chain}.n" "${st}/${chain}"
    ;;
  -D)
    shift || true
    rule="$*"
    [ -f "${st}/${chain}" ] || exit 1
    grep -Fxq -- "${rule}" "${st}/${chain}" || exit 1
    grep -Fxv -- "${rule}" "${st}/${chain}" > "${st}/${chain}.n" || true
    mv "${st}/${chain}.n" "${st}/${chain}"
    ;;
  *)
    exit 0
    ;;
esac
FAKE
chmod +x "${BIN}/iptables"

# Fake-docker: liefert nur das Compose-Subnetz.
cat > "${BIN}/docker" <<'FAKE'
#!/usr/bin/env bash
if [ "${1:-}" = "network" ] && [ "${2:-}" = "inspect" ] && [ "${3:-}" = "coder_default" ]; then
  printf '%s\n' "${FAKE_DOCKER_SUBNET:-172.18.0.0/16}"
  exit 0
fi
exit 1
FAKE
chmod +x "${BIN}/docker"

: > "${WORK}/oidc.env"

run_script() {
  local env_file="${1:-${WORK}/oidc.env}" state="${2:-${ST}}"
  rm -f "${CALLS}"
  OIDC_ENV_FILE="${env_file}" \
    FAKE_IPT_STATE="${state}" FAKE_IPT_CALLS="${CALLS}" \
    FAKE_DOCKER_SUBNET="172.18.0.0/16" \
    PATH="${BIN}:${PATH}" bash "${SCRIPT}"
}

# --- Frischer Lauf ----------------------------------------------------------
RC=0
run_script > "${WORK}/out1.txt" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && pass "Frischer Lauf: rc 0" || fail "Frischer Lauf: rc=${RC} ($(cat "${WORK}/out1.txt"))"
[ -f "${ST}/DOCKER-USER" ] && pass "Kette DOCKER-USER liegt an" || fail "Kette DOCKER-USER fehlt"
RULES="$(cat "${ST}/DOCKER-USER" 2>/dev/null || true)"
[ "$(printf '%s\n' "${RULES}" | grep -c . || true)" -eq 3 ] \
  && pass "genau 3 Regeln angelegt" \
  || fail "Regelanzahl=$(printf '%s\n' "${RULES}" | grep -c . || true) (erwartet 3)"
printf '%s\n' "${RULES}" | grep -Fxq -- "${RETURN_RULE}" \
  && pass "RETURN-Regel fuer Rueckverkehr liegt an" || fail "RETURN-Regel fehlt"
[ "$(printf '%s\n' "${RULES}" | sed -n '1p')" = "${RETURN_RULE}" ] \
  && pass "RETURN-Regel steht auf Position 1 (vor den DROPs)" \
  || fail "RETURN-Regel steht nicht auf Position 1"
printf '%s\n' "${RULES}" | grep -Fxq -- "${DROP10}" \
  && pass "10.0.0.0/8 wird gesperrt" || fail "10.0.0.0/8 fehlt"
printf '%s\n' "${RULES}" | grep -Fxq -- "${DROP192}" \
  && pass "192.168.0.0/16 wird gesperrt" || fail "192.168.0.0/16 fehlt"
printf '%s\n' "${RULES}" | grep -q "172.16.0.0/12" \
  && fail "Docker-Netze 172.16.0.0/12 werden blockiert" \
  || pass "Docker-Netze 172.16.0.0/12 bleiben offen"
[ "$(grep -c '^-I DOCKER-USER' "${CALLS}" || true)" -eq 3 ] \
  && pass "genau drei -I-Aufrufe" || fail "-I-Aufrufe=$(grep -c '^-I' "${CALLS}" || true) (erwartet 3)"

# --- Zweiter Lauf (idempotent) ----------------------------------------------
RC=0
run_script > "${WORK}/out2.txt" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && pass "Zweiter Lauf: rc 0" || fail "Zweiter Lauf: rc=${RC} ($(cat "${WORK}/out2.txt"))"
RULES2="$(cat "${ST}/DOCKER-USER")"
[ "$(printf '%s\n' "${RULES2}" | grep -c . || true)" -eq 3 ] \
  && pass "Regeln nicht verdoppelt" || fail "Regelanzahl nach 2. Lauf=$(printf '%s\n' "${RULES2}" | grep -c . || true)"
[ "$(grep -c '^-I DOCKER-USER' "${CALLS}" || true)" -eq 0 ] \
  && pass "kein zweites -I (idempotent)" \
  || fail "-I beim zweiten Lauf: $(grep -c '^-I' "${CALLS}" || true)"
[ "$(printf '%s\n' "${RULES2}" | sed -n '1p')" = "${RETURN_RULE}" ] \
  && pass "RETURN bleibt auf Position 1" || fail "RETURN nicht mehr auf Position 1"

# --- Vorhandene Kette, leer -------------------------------------------------
RC=0
rm -f "${ST}/DOCKER-USER"
: > "${ST}/DOCKER-USER"
run_script > "${WORK}/out3.txt" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && pass "Leere Kette: rc 0" || fail "Leere Kette: rc=${RC}"
[ "$(grep -c . "${ST}/DOCKER-USER" || true)" -eq 3 ] \
  && pass "Leere Kette wird befuellt" || fail "Leere Kette: Regeln=$(grep -c . "${ST}/DOCKER-USER" || true)"

# --- Vorhandene Kette, nur eine der beiden Netze ----------------------------
RC=0
printf '%s\n' "${DROP10}" > "${ST}/DOCKER-USER"
run_script > "${WORK}/out4.txt" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && pass "Halb gefuellte Kette: rc 0" || fail "Halb gefuellte Kette: rc=${RC}"
[ "$(grep -c . "${ST}/DOCKER-USER" || true)" -eq 3 ] \
  && pass "fehlende Regel wird ergaenzt" \
  || fail "Halb gefuellte Kette: Regeln=$(grep -c . "${ST}/DOCKER-USER" || true) (erwartet 3)"
[ "$(grep -cF -- "${DROP10}" "${ST}/DOCKER-USER" || true)" -eq 1 ] \
  && pass "vorhandene Regel nicht dupliziert" || fail "10/8 doppelt"

# --- Altbestand: RETURN steht hinter den DROPs ------------------------------
RC=0
printf '%s\n%s\n%s\n' "${DROP10}" "${DROP192}" "${RETURN_RULE}" > "${ST}/DOCKER-USER"
run_script > "${WORK}/out5.txt" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && pass "Altbestand mit RETURN unten: rc 0" || fail "Altbestand: rc=${RC}"
[ "$(printf '%s\n' "$(cat "${ST}/DOCKER-USER")" | sed -n '1p')" = "${RETURN_RULE}" ] \
  && pass "RETURN wird bei Altbestand nach Position 1 gezogen" \
  || fail "RETURN bleibt bei Altbestand unten"
[ "$(grep -c . "${ST}/DOCKER-USER" || true)" -eq 3 ] \
  && pass "Altbestand bleibt bei 3 Regeln" || fail "Altbestand: Regeln=$(grep -c . "${ST}/DOCKER-USER" || true)"
[ "$(grep -cF -- "${RETURN_RULE}" "${ST}/DOCKER-USER" || true)" -eq 1 ] \
  && pass "RETURN nicht dupliziert" || fail "RETURN doppelt"
[ "$(grep -c '^-I DOCKER-USER 1 -m conntrack' "${CALLS}" || true)" -eq 1 ] \
  && pass "genau ein -I fuer die RETURN-Regel" \
  || fail "RETURN-I-Aufrufe=$(grep -c '^-I DOCKER-USER 1 -m conntrack' "${CALLS}" || true) (erwartet 1)"
[ "$(grep -c '^-I DOCKER-USER 1 -d ' "${CALLS}" || true)" -eq 0 ] \
  && pass "DROP-Regeln bleiben beim Altbestand unangetastet" \
  || fail "DROP-Regeln wurden beim Altbestand neu gesetzt"

# --- OIDC-Ausnahme fuer den internen Issuer --------------------------------
ST_OIDC="${WORK}/state-oidc"
mkdir -p "${ST_OIDC}"
cat > "${WORK}/oidc-exception.env" <<'EOF'
OIDC_ENABLED=true
OIDC_INTERNAL_HOST=10.0.0.1
CODER_OIDC_ISSUER_URL=https://example.invalid
CODER_OIDC_CLIENT_ID=test
CODER_OIDC_CLIENT_SECRET=test
EOF
RC=0
run_script "${WORK}/oidc-exception.env" "${ST_OIDC}" > "${WORK}/out6.txt" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && pass "OIDC-Ausnahme: rc 0" || fail "OIDC-Ausnahme: rc=${RC} ($(cat "${WORK}/out6.txt"))"
OIDC_RULES="$(cat "${ST_OIDC}/DOCKER-USER" 2>/dev/null || true)"
[ "$(printf '%s\n' "${OIDC_RULES}" | grep -c . || true)" -eq 4 ] \
  && pass "OIDC-Ausnahme: 4 Regeln" \
  || fail "OIDC-Ausnahme: Regeln=$(printf '%s\n' "${OIDC_RULES}" | grep -c . || true) (erwartet 4)"
[ "$(printf '%s\n' "${OIDC_RULES}" | sed -n '1p')" = "${RETURN_RULE}" ] \
  && pass "OIDC-Ausnahme: RETURN bleibt auf Position 1" \
  || fail "OIDC-Ausnahme: RETURN nicht auf Position 1"
if printf '%s\n' "${OIDC_RULES}" | sed -n '2p' \
    | grep -Fxq -- "-s 172.18.0.0/16 -d 10.0.0.1/32 -p tcp --dport 443 -j RETURN"; then
  pass "OIDC-Ausnahme steht auf Position 2"
else
  fail "OIDC-Ausnahme fehlt/falsch: $(printf '%s\n' "${OIDC_RULES}" | sed -n '2p')"
fi
if printf '%s\n' "${OIDC_RULES}" | sed -n '3p' | grep -q 'DROP'; then
  pass "DROPs stehen hinter der OIDC-Ausnahme"
else
  fail "DROPs nicht hinter der OIDC-Ausnahme"
fi
RC=0
run_script "${WORK}/oidc-exception.env" "${ST_OIDC}" > "${WORK}/out7.txt" 2>&1 || RC=$?
if [ "${RC}" -eq 0 ] && [ "$(grep -c '^-I DOCKER-USER' "${CALLS}" || true)" -eq 0 ]; then
  pass "OIDC-Ausnahme: zweiter Lauf ohne -I"
else
  fail "OIDC-Ausnahme: -I beim zweiten Lauf oder rc=${RC}"
fi
sed 's/10\.0\.0\.1/10.0.0.2/' "${WORK}/oidc-exception.env" > "${WORK}/oidc-moved.env"
RC=0
run_script "${WORK}/oidc-moved.env" "${ST_OIDC}" > "${WORK}/out7b.txt" 2>&1 || RC=$?
OIDC_MOVED="$(cat "${ST_OIDC}/DOCKER-USER" 2>/dev/null || true)"
if [ "${RC}" -eq 0 ] \
  && [ "$(printf '%s\n' "${OIDC_MOVED}" | grep -c . || true)" -eq 4 ] \
  && printf '%s\n' "${OIDC_MOVED}" | grep -q -- '-d 10.0.0.2/32' \
  && ! printf '%s\n' "${OIDC_MOVED}" | grep -q -- '-d 10.0.0.1/32'; then
  pass "OIDC-Hostwechsel entfernt die alte Ausnahme"
else
  fail "OIDC-Hostwechsel: rc=${RC}, Regeln=$(printf '%s\n' "${OIDC_MOVED}" | grep -c . || true)"
fi

printf 'OIDC_ENABLED=false\nOIDC_INTERNAL_HOST=10.0.0.2\n' > "${WORK}/oidc-off.env"
RC=0
run_script "${WORK}/oidc-off.env" "${ST_OIDC}" > "${WORK}/out7c.txt" 2>&1 || RC=$?
if [ "${RC}" -eq 0 ] && [ "$(grep -c . "${ST_OIDC}/DOCKER-USER" 2>/dev/null || true)" -eq 3 ]; then
  pass "OIDC_ENABLED=false entfernt die Ausnahme"
else
  fail "OIDC_ENABLED=false: rc=${RC}, Regeln=$(grep -c . "${ST_OIDC}/DOCKER-USER" 2>/dev/null || true)"
fi

cat > "${WORK}/oidc-auto.env" <<'EOF'
OIDC_ENABLED=auto
OIDC_INTERNAL_HOST=10.0.0.1
CODER_OIDC_CLIENT_ID=''
CODER_OIDC_CLIENT_SECRET=''
EOF
if run_script "${WORK}/oidc-auto.env" "${ST_OIDC}" && [ "$(wc -l < "${ST_OIDC}/DOCKER-USER")" -eq 3 ]; then
  pass "auto mit leeren, zitierten Zugangsdaten öffnet keine Ausnahme"
else
  fail "auto ohne Zugangsdaten: unerwartete Ausnahme"
fi

ST_BAD="${WORK}/state-bad"
mkdir -p "${ST_BAD}"
printf 'OIDC_INTERNAL_HOST=10.0.0.999\n' > "${WORK}/oidc-bad.env"
RC=0
run_script "${WORK}/oidc-bad.env" "${ST_BAD}" > "${WORK}/out8.txt" 2>&1 || RC=$?
if [ "${RC}" -eq 0 ] && [ "$(grep -c . "${ST_BAD}/DOCKER-USER" 2>/dev/null || true)" -eq 3 ]; then
  pass "ungueltige OIDC_INTERNAL_HOST erzeugt keine Ausnahme"
else
  fail "ungueltige OIDC_INTERNAL_HOST: rc=${RC}, Regeln=$(grep -c . "${ST_BAD}/DOCKER-USER" 2>/dev/null || true)"
fi

# --- Statische Verankerung --------------------------------------------------
grep -qF 'coder-egress-firewall.service' "${SETUP}" \
  && pass "systemd-Unit steht im Setup" || fail "systemd-Unit fehlt im Setup"
grep -qF 'After=docker.service' "${SETUP}" \
  && pass "Unit haengt an docker.service" || fail "After=docker.service fehlt"
grep -qF 'ExecStart=/opt/coder/workspace-egress.sh' "${SETUP}" \
  && pass "ExecStart zeigt auf das deployte Skript" || fail "ExecStart-Pfad fehlt"
grep -qF 'systemctl restart coder-egress-firewall.service' "${SETUP}" \
  && pass "Setup fuehrt restart aus" || fail "systemctl restart fehlt"
grep -qF 'iptables -C DOCKER-USER -d "${_net}" -j DROP' "${SETUP}" \
  && pass "Abschlusscheck prueft beide Netze" || fail "Check-Schleife fehlt im Setup"
grep -qF "grep -q -- '-m conntrack --ctstate .*ESTABLISHED.*-j RETURN'" "${SETUP}" \
  && pass "Abschlusscheck prueft die RETURN-Regel" || fail "RETURN-Check fehlt im Setup"
grep -qF '172.16.0.0/12' "${SCRIPT}" \
  && fail "Skript sperrt Docker-Netze (172.16.0.0/12)" \
  || pass "Skript laesst Docker-Netze offen"
grep -qF '10.16.0.0/12' "${SCRIPT}" "${SETUP}" \
  && fail "harte Schulnetz-IP im Egress-Pfad" \
  || pass "keine hart kodierte Schulnetz-IP"

if [ "${FAIL}" -eq 0 ]; then
  echo "T-B2-011: ALLE PRUEFUNGEN BESTANDEN"
else
  echo "T-B2-011: FEHLGESCHLAGEN"
fi
exit "${FAIL}"
