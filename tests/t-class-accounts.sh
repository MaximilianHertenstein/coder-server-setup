#!/bin/bash
# Klassenzugänge mit lokaler API-Attrappe, ohne Netzzugriff.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CREATE="${REPO_ROOT}/tools/create-class-accounts.sh"
DELETE="${REPO_ROOT}/tools/delete-class-accounts.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
OUT="$WORK/out"
PW_BLOCK="$WORK/password.sh"
export CODER_URL=https://example.invalid CODER_SESSION_TOKEN=synthetic-token
export CALLS="$WORK/calls" ACCOUNT="$WORK/account"
export PATH="$WORK:$PATH"
cat > "$WORK/curl" <<'FAKE'
#!/bin/bash
set -eu
while [ $# -gt 1 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -o) out=$2; shift ;;
  esac
  shift
done
echo "$method ${1#*/api/v2/}" >> "$CALLS"
code=200
case "$1" in
  */users/me) echo '{"id":"me","organization_ids":["org"],"roles":[{"name":"owner"}]}' > "$out" ;;
  */users/10a-01)
    if [ "${NEW:-}" = yes ]; then code=404; else cat "$ACCOUNT" > "$out"; fi ;;
  */users)
    if [ "$method" = POST ]; then
      jq -e '.username=="10a-01" and .login_type=="password" and .roles==["member"]
        and (.password | test("^[A-HJ-NP-Za-km-z2-9]{14}$"))' >/dev/null
      code=201
    else
      jq -s '{count:length,users:.}' "$ACCOUNT" > "$out"
    fi ;;
  */users/student/status/suspend|*/users/student) code=204 ;;
  */workspaces\?*)
    if [ "${FOREIGN:-}" = yes ]; then
      echo '{"count":1,"workspaces":[{"owner_id":"other","id":"ws"}]}' > "$out"
    else
      echo '{"count":0,"workspaces":[]}' > "$out"
    fi ;;
  */users/student/password)
    jq -e '.password | test("^[A-HJ-NP-Za-km-z2-9]{14}$")' >/dev/null
    code=204 ;;
  *) exit 99 ;;
esac
printf '%s' "$code"
if [ "${BROKEN:-}" = yes ]; then exit 18; fi
FAKE
printf '#!/bin/bash\nexit 0\n' > "$WORK/typst"
chmod +x "$WORK/curl" "$WORK/typst"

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

member='{"id":"student","username":"10a-01","login_type":"password","email":"10a-01@example.test","roles":[]}'
reset_one() { "$CREATE" --class 10a --count 1 --out "$WORK" --reset > "$OUT" 2>&1; }
delete_one() { "$DELETE" --class 10a --yes --confirm-class 10a > "$OUT" 2>&1; }
for change in '.is_service_account=true' '.roles=[{"name":"owner"}]' '.roles=[{"name":"template-admin"}]' \
    '.login_type="oidc"' '.id="me"' 'del(.roles)' '.email="private@example.test"'; do
  jq "$change" <<< "$member" > "$ACCOUNT"
  : > "$CALLS"
  if reset_one || delete_one || grep -qv '^GET ' "$CALLS"; then
    fail "geschütztes Konto akzeptiert: $change"
  else
    pass "Reset und Löschung blockiert: $change"
  fi
done
echo "$member" > "$ACCOUNT"
: > "$CALLS"
if FOREIGN=yes delete_one || ! grep -q 'fremder Workspace' "$OUT" || grep -qv '^GET ' "$CALLS"; then
  fail "falscher Besitzer stoppt die Löschung nicht vor der Kontosperre"
else
  pass "fremder Workspace stoppt die Löschung vor der Kontosperre"
fi
if BROKEN=yes reset_one || grep -qv '^GET ' "$CALLS"; then
  fail "abgebrochene HTTP-200-Antwort wurde akzeptiert"
else
  pass "abgebrochene HTTP-200-Antwort stoppt den Reset"
fi
if reset_one && grep -qx 'PUT users/student/password' "$CALLS"; then
  pass "Passwortwechsel für Mitglied ohne Zusatzrollen per geprüfter Konto-ID"
else
  fail "Passwortwechsel eines regulären Mitglieds fehlgeschlagen"
fi
: > "$CALLS"
if NEW=yes reset_one && grep -qx 'POST users' "$CALLS"; then
  pass "Neues Mitglied erhält ein lokales Passwort per JSON"
else
  fail "Fehler beim Anlegen eines Mitglieds"
fi
: > "$CALLS"
if delete_one && [ "$(grep -v '^GET ' "$CALLS")" = $'PUT users/student/status/suspend\nDELETE users/student' ]; then
  pass "Mitglied ohne Workspaces wird erst gesperrt, dann gelöscht"
else
  fail "Unerwartete API-Aufrufe beim Löschen"
fi

if [ "${FAIL}" -eq 0 ]; then
  echo "T-CLASS-ACCOUNTS: ALLE PRUEFUNGEN BESTANDEN"
fi
exit "${FAIL}"
