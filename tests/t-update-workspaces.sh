#!/bin/bash
# update-workspaces.sh: Auswahl der veralteten, gestoppten Workspaces.
# Läuft mit Offline-Fixtures und gefälschter CLI/API, ohne Server.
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
  {"Template": {"name": "python", "active_version_id": "66666666-6666-6666-6666-666666666666"}}
]
EOF

cat > "${WORK}/fixture/workspaces.json" <<EOF
[
  {"name": "alt-1", "id": "aaaaaaaa-0000-0000-0000-000000000001", "template_name": "sql",
   "latest_build": {"status": "stopped", "template_version_id": "22222222-2222-2222-2222-222222222222"}},
  {"name": "alt-2", "id": "aaaaaaaa-0000-0000-0000-000000000002", "template_name": "sql",
   "latest_build": {"status": "stopped", "template_version_id": "33333333-3333-3333-3333-333333333333"}},
  {"name": "neu", "id": "aaaaaaaa-0000-0000-0000-000000000003", "template_name": "sql",
    "latest_build": {"status": "failed", "template_version_id": "${ACTIVE}"}},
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
bash "${TOOL}" --from-json "${WORK}/fixture" --template sql --limit 1 > "${OUT1}"
[ "$(grep -c 'würde aktualisieren:' "$OUT1" || true)" -eq 1 ] && grep -q 'würde aktualisieren: alt-1' "$OUT1" \
  && pass "Trockenlauf beachtet --limit" || fail "Trockenlauf zeigt eine andere Auswahl als --apply"

bash "${TOOL}" --from-json "${WORK}/fixture" --template sql --workspace alt-1 > "${OUT1}"
grep -q 'Veraltet: 1 ' "${OUT1}" \
  && pass "--workspace beschränkt die Auswahl" \
  || fail "--workspace wirkt nicht"

bash "$TOOL" --from-json "$WORK/fixture" --template sql --workspace neu > "$OUT1"
if grep -q 'Veraltet: 0' "$OUT1" && grep -q 'WARNUNG: Letzter Build fehlgeschlagen: 1' "$OUT1"; then
  pass "aktuelle Version verdeckt keinen fehlgeschlagenen Build"
else
  fail "Fehlerstatus auf aktueller Version fehlt"
fi

if bash "${TOOL}" --from-json "${WORK}/fixture" --template gibt-es-nicht > /dev/null 2>&1; then
  fail "unbekanntes Template wird akzeptiert"
else
  pass "unbekanntes Template wird abgelehnt"
fi

if bash "${TOOL}" --from-json "${WORK}/fixture" --template sql --apply > "$WORK/offline-apply.out" 2>&1 \
    || ! grep -q 'offline; --apply ist dabei nicht erlaubt' "$WORK/offline-apply.out"; then
  fail "--from-json akzeptiert --apply"
else
  pass "--from-json lehnt --apply ab"
fi

# Namen sind nur pro Besitzer eindeutig: eine Einzelprobe darf nicht zwei
# gleichnamige Arbeitsplätze verschiedener Besitzer auswählen.
mkdir "$WORK/ambiguous"
cp "$WORK/fixture/templates.json" "$WORK/ambiguous/templates.json"
jq '.[0:2] | .[1].name = .[0].name' "$WORK/fixture/workspaces.json" > "$WORK/ambiguous/workspaces.json"
if bash "$TOOL" --from-json "$WORK/ambiguous" --template sql --workspace alt-1 > /dev/null 2>&1; then
  fail "mehrdeutiger Workspace-Name wird als Einzelprobe akzeptiert"
else
  pass "mehrdeutiger Workspace-Name wird abgelehnt"
fi

# Echter Schreibpfad mit Fake-CLI/API, niemals Netz oder echter Login.
mkdir "$WORK/bin"
cat > "$WORK/bin/coder" <<'FAKE'
#!/bin/bash
echo "CLI $1" >> "$CALLS"
case "$1" in
  list) cat "$FIXTURE/workspaces.json" ;;
  templates) cat "$FIXTURE/templates.json" ;;
  *) exit 99 ;;
esac
FAKE
cat > "$WORK/bin/curl" <<'FAKE'
#!/bin/bash
url=${!#}
printf '%s\n' "$*" >> "$CALLS"
case "$url" in
  */workspacebuilds/*)
    if [ "$SCENARIO" = timeout ]; then
      echo '{"job":{"status":"running"}}'
    else
      echo '{"job":{"status":"succeeded"}}'
    fi ;;
  */builds)
    if [ "$SCENARIO" = conflict ]; then exit 22; fi
    echo '{"id":"bbbbbbbb-1111-2222-3333-444444444444"}' ;;
  */workspaces/*)
    active_now=$ACTIVE
    if [[ $url == */aaaaaaaa-0000-0000-0000-000000000005 ]]; then active_now=66666666-6666-6666-6666-666666666666; fi
    status=stopped
    installed=22222222-2222-2222-2222-222222222222
    case "$SCENARIO" in
      read-error) exit 22 ;;
      started) status=running ;;
      current) installed=$ACTIVE ;;
      template-changed) active_now=dddddddd-1111-2222-3333-444444444444 ;;
    esac
    printf '{"template_active_version_id":"%s","latest_build":{"status":"%s","template_version_id":"%s"}}\n' \
      "$active_now" "$status" "$installed" ;;
  *) exit 99 ;;
esac
FAKE
chmod +x "$WORK/bin/"*
batch() {
  PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" ACTIVE="$ACTIVE" CALLS="$WORK/calls" \
    SCENARIO=normal CODER_URL=https://example.invalid CODER_CONFIG_DIR="$WORK/no-login" \
    CODER_SESSION_TOKEN=synthetic-token bash "$TOOL" --apply --limit 2 --template "$1" > "$OUT" 2>&1
}
: > "$WORK/calls"
if batch python,sql && [ "$(grep -c '^CLI ' "$WORK/calls" || true)" -eq 2 ] &&
   [ "$(grep -c -- '-X POST' "$WORK/calls" || true)" -eq 2 ] &&
   grep -q '66666666.*000005/builds' "$WORK/calls" && grep -q "$ACTIVE.*000001/builds" "$WORK/calls"; then
  pass "gemeinsamer Abruf, globales Limit und richtige Zielversion je Template"
else
  fail "Mehrfachauswahl mit --limit fehlerhaft"
fi
for names in sql,unbekannt sql,sql; do
  : > "$WORK/calls"
  if batch "$names" || grep -q -- '-X POST' "$WORK/calls"; then
    fail "$names: ungültige Auswahl nicht vor dem ersten Auftrag abgelehnt"
  else
    pass "$names: kompletter Abbruch vor dem ersten Auftrag"
  fi
done
: > "$WORK/calls"
mkdir "$WORK/login"
echo 'https://school.invalid/templates' > "$WORK/login/url"
echo 'synthetic-school' > "$WORK/login/session"
for tool in diagnose update-workspaces exam-workspaces; do
  case "$tool" in
    diagnose) args=() ;;
    update-workspaces) args=(--template sql --apply) ;;
    exam-workspaces) args=(snapshot --out "$WORK/snapshot.tsv") ;;
  esac
  if PATH="$WORK/bin:$PATH" CALLS="$WORK/calls" CODER_CONFIG_DIR="$WORK/login" \
      CODER_URL=http://127.0.0.1:3000 CODER_SESSION_TOKEN="" \
      bash "$REPO_ROOT/tools/$tool.sh" "${args[@]}" > "$OUT" 2>&1 \
      || [ -s "$WORK/calls" ] || ! grep -q 'weicht vom CLI-Login ab' "$OUT"; then
    fail "$tool: fremdes Ziel nicht vor dem ersten Aufruf abgewiesen"
  else
    pass "$tool: Schulsitzung bleibt bei abweichender Ziel-URL lokal"
  fi
done
if PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" CALLS="$WORK/calls" \
    CODER_URL=https://example.invalid CODER_CONFIG_DIR="$WORK/no-login" CODER_SESSION_TOKEN="" \
    bash "$TOOL" --template sql --apply > "$WORK/no-token.out" 2>&1 \
    || [ -s "$WORK/calls" ] || ! grep -q 'kein Token' "$WORK/no-token.out"; then
  fail "Schreibpfad ohne Token bricht nicht vor dem API-Aufruf ab"
else
  pass "Schreibpfad ohne Token bricht vor dem API-Aufruf ab"
fi
for scenario in normal started current read-error template-changed conflict timeout; do
  : > "$WORK/calls"
  PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" ACTIVE="$ACTIVE" \
    CALLS="$WORK/calls" SCENARIO="$scenario" CODER_URL=https://example.invalid \
    CODER_CONFIG_DIR="$WORK/no-login" CODER_SESSION_TOKEN=synthetic-token \
    bash "$TOOL" --template sql --workspace alt-1 --apply --timeout 1 \
      > "$WORK/$scenario.out" 2>&1 && rc=0 || rc=$?
  posts=$(grep -c '\-X POST' "$WORK/calls" || true)
  case "$scenario" in
    normal) [ "$rc" -eq 0 ] && [ "$posts" -eq 1 ] \
      && pass "Schreibpfad aktualisiert genau einen gestoppten Workspace" \
      || fail "Schreibpfad mit Fakes scheitert" ;;
    started|current) [ "$rc" -eq 0 ] && [ "$posts" -eq 0 ] \
      && pass "$scenario: zwischenzeitlich geänderten Workspace ohne Stop übersprungen" \
      || fail "$scenario: veralteter Snapshot wird weiter verwendet" ;;
    template-changed) [ "$rc" -eq 1 ] && [ "$posts" -eq 0 ] \
      && grep -q 'aktive Template-Version inzwischen geändert' "$WORK/$scenario.out" \
      && pass "wechselnde aktive Template-Version stoppt die Migration vor einem Build" \
      || fail "veraltete Template-Version wird weiterhin angewendet" ;;
    read-error|conflict) [ "$rc" -ne 0 ] \
      && pass "$scenario: API-Fehler wird gemeldet" \
      || fail "$scenario: API-Fehler bleibt unbemerkt" ;;
    timeout) [ "$rc" -eq 75 ] && grep -q 'läuft weiter' "$WORK/$scenario.out" \
      && pass "Timeout meldet offenen Build statt falschem Fehlschlag" \
      || fail "Timeout-Bericht fehlt oder ist falsch" ;;
  esac
done

: > "$WORK/calls"
if PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" ACTIVE="$ACTIVE" CALLS="$WORK/calls" \
    SCENARIO=started CODER_CONFIG_DIR="$WORK/login" CODER_URL=https://school.invalid/ CODER_SESSION_TOKEN="" \
    bash "$TOOL" --template sql --limit 1 --apply > "$OUT" 2>&1 \
    && [ "$(grep -c 'https://school.invalid/api/v2/workspaces/' "$WORK/calls" || true)" -eq 1 ] \
    && grep -q '1 übersprungen' "$OUT"; then
  pass "passender CLI-Login: --limit zieht nach einem Nutzerstart keinen weiteren Workspace nach"
else
  fail "CLI-Login oder --limit bei Nutzerstart fehlerhaft"
fi

# Eine verlorene POST-Antwort beweist nicht, dass der Server keinen Build
# angelegt hat. Nicht den nächsten Workspace bearbeiten oder blind neu posten.
: > "$WORK/calls"
PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" ACTIVE="$ACTIVE" \
  CALLS="$WORK/calls" SCENARIO=conflict CODER_URL=https://example.invalid \
  CODER_CONFIG_DIR="$WORK/no-login" CODER_SESSION_TOKEN=synthetic-token \
  bash "$TOOL" --template sql --apply --timeout 1 > "$WORK/unknown-post.out" 2>&1 && rc=0 || rc=$?
posts=$(grep -c '\-X POST' "$WORK/calls" || true)
if [ "$rc" -eq 75 ] && [ "$posts" -eq 1 ] && grep -q 'nicht bestätigt' "$WORK/unknown-post.out"; then
  pass "unbestätigter Build-Auftrag stoppt den Batch statt einen Fehlschlag zu behaupten"
else
  fail "unbestätigter Build-Auftrag wird als sicher fehlgeschlagen behandelt"
fi

exit "${FAIL}"
