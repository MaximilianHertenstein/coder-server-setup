#!/bin/bash
# update-workspaces.sh: Auswahl der veralteten, gestoppten Workspaces.
# Läuft ohne Server über --from-json; der Schreibpfad wird nicht berührt.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${REPO_ROOT}/tools/update-workspaces.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/fixture"

ACTIVE="11111111-1111-1111-1111-111111111111"

cat > "${WORK}/fixture/templates.json" <<EOF
[
  {"Template": {"name": "sql", "active_version_id": "${ACTIVE}"}},
  {"Template": {"name": "python", "active_version_id": "${ACTIVE}"}}
]
EOF

cat > "${WORK}/fixture/workspaces.json" <<EOF
[
  {"name": "alt-1", "id": "aaaaaaaa-0000-0000-0000-000000000001", "template_name": "sql",
   "latest_build": {"status": "stopped", "template_version_id": "22222222-2222-2222-2222-222222222222"}},
  {"name": "alt-2", "id": "aaaaaaaa-0000-0000-0000-000000000002", "template_name": "sql",
   "latest_build": {"status": "stopped", "template_version_id": "33333333-3333-3333-3333-333333333333"}},
  {"name": "neu", "id": "aaaaaaaa-0000-0000-0000-000000000003", "template_name": "sql",
   "latest_build": {"status": "stopped", "template_version_id": "${ACTIVE}"}},
  {"name": "laeuft", "id": "aaaaaaaa-0000-0000-0000-000000000004", "template_name": "sql",
   "latest_build": {"status": "running", "template_version_id": "44444444-4444-4444-4444-444444444444"}},
  {"name": "python-ws", "id": "aaaaaaaa-0000-0000-0000-000000000005", "template_name": "python",
   "latest_build": {"status": "stopped", "template_version_id": "55555555-5555-5555-5555-555555555555"}}
]
EOF

OUT="${WORK}/out.txt"
if bash "${TOOL}" --from-json "${WORK}/fixture" --template sql > "${OUT}" 2>"${WORK}/err.txt"; then
  pass "Trockenlauf läuft durch"
else
  fail "Trockenlauf bricht ab: $(head -3 "${WORK}/err.txt")"
fi

grep -q 'Veraltet: 3 (davon gestoppt: 2, andere: 1)' "${OUT}" \
  && pass "zählt veraltete und gestoppte Workspaces richtig" \
  || fail "Zählung falsch: $(grep Veraltet "${OUT}")"

grep -q 'würde aktualisieren: alt-1' "${OUT}" \
  && pass "listet alt-1 zur Aktualisierung" \
  || fail "alt-1 fehlt"

grep -q 'würde aktualisieren: alt-2' "${OUT}" \
  && pass "listet alt-2 zur Aktualisierung" \
  || fail "alt-2 fehlt"

if grep -q 'würde aktualisieren: neu' "${OUT}"; then
  fail "aktueller Workspace wird angefasst"
else
  pass "überspringt Workspaces auf der aktiven Version"
fi

if grep -q 'würde aktualisieren: laeuft' "${OUT}"; then
  fail "laufender Workspace wird angefasst"
else
  pass "überspringt laufende Workspaces"
fi

if grep -q 'würde aktualisieren: python-ws' "${OUT}"; then
  fail "Workspace eines anderen Templates wird angefasst"
else
  pass "überspringt andere Templates"
fi

grep -q 'wird nichts geändert' "${OUT}" \
  && pass "Trockenlauf weist auf --apply hin" \
  || fail "Hinweis auf --apply fehlt"

OUT1="${WORK}/out1.txt"
bash "${TOOL}" --from-json "${WORK}/fixture" --template sql --workspace alt-1 > "${OUT1}"
grep -q 'Veraltet: 1 ' "${OUT1}" \
  && pass "--workspace beschränkt die Auswahl" \
  || fail "--workspace wirkt nicht"

if bash "${TOOL}" --from-json "${WORK}/fixture" --template gibt-es-nicht > /dev/null 2>&1; then
  fail "unbekanntes Template wird akzeptiert"
else
  pass "unbekanntes Template wird abgelehnt"
fi

# Schreibpfad ohne Token: muss abbrechen, ohne das Netz zu berühren.
if CODER_CONFIG_DIR="${WORK}/kein-login" CODER_SESSION_TOKEN="" \
  bash "${TOOL}" --from-json "${WORK}/fixture" --template sql --apply > /dev/null 2>&1; then
  fail "--apply ohne Token läuft weiter"
else
  pass "--apply ohne Token bricht ab"
fi

exit "${FAIL}"
