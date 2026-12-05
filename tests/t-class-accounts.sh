#!/bin/bash
# Klassenzugänge: Schutz vor einem falschen --class bei --yes und
# Passwortformat. Keine API-Aufrufe, keine Produktion.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CREATE="${REPO_ROOT}/tools/create-class-accounts.sh"
DELETE="${REPO_ROOT}/tools/delete-class-accounts.sh"

OUT="$(mktemp)"
trap 'rm -f "${OUT}"' EXIT

RC=0
"${DELETE}" --class 10a --yes > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 1 ] && pass "delete --yes ohne Bestätigung: Exit 1" \
  || fail "delete --yes ohne Bestätigung: rc=${RC}"
grep -q -- '--confirm-class' "${OUT}" && pass "Fehlermeldung nennt --confirm-class" \
  || fail "Fehlermeldung nennt --confirm-class nicht: $(cat "${OUT}")"

RC=0
"${DELETE}" --class 10a --yes --confirm-class 10b > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 1 ] && pass "delete --yes mit falscher Bestätigung: Exit 1" \
  || fail "delete --yes mit falscher Bestätigung: rc=${RC}"

RC=0
"${DELETE}" --help > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && grep -q -- '--confirm-class' "${OUT}" \
  && pass "delete --help nennt --confirm-class" \
  || fail "delete --help unvollständig (rc=${RC})"

PW_BLOCK="$(mktemp)"
trap 'rm -f "${OUT}" "${PW_BLOCK}"' EXIT
awk '/^gen_password\(\)/{f=1} f{print} f && /^}$/{exit}' "${CREATE}" > "${PW_BLOCK}"
[ -s "${PW_BLOCK}" ] && pass "gen_password extrahiert" || fail "gen_password fehlt"
bash -n "${PW_BLOCK}" && pass "gen_password syntaktisch gültig" || fail "gen_password-Syntax"

# shellcheck source=/dev/null
. "${PW_BLOCK}"
export PASSWORD_LENGTH=14
export PASSWORD_CHARSET="A-HJ-NP-Za-km-z2-9"
PW_OK=1
for _ in $(seq 1 20); do
  pw="$(gen_password)"
  [ "${#pw}" -eq 14 ] || PW_OK=0
  [[ "${pw}" =~ ^[A-HJ-NP-Za-km-z2-9]{14}$ ]] || PW_OK=0
done
[ "${PW_OK}" -eq 1 ] && pass "20 Passwörter: 14 Zeichen, erlaubter Zeichensatz" \
  || fail "Passwortformat weicht ab"

if [ "${FAIL}" -eq 0 ]; then
  echo "T-CLASS-ACCOUNTS: ALLE PRUEFUNGEN BESTANDEN"
fi
exit "${FAIL}"
