#!/bin/bash
# exam-workspaces.sh: Snapshot, Status, Alarm und Stop-Auswahl.
# Läuft mit Fixtures und gefälschtem curl, ohne Server.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${REPO_ROOT}/tools/exam-workspaces.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/fixture" "${WORK}/bin"

OLD1="aaaaaaaa-0000-0000-0000-000000000001"
OLD2="aaaaaaaa-0000-0000-0000-000000000002"
NEW1="aaaaaaaa-0000-0000-0000-000000000003"
BAD1="aaaaaaaa-0000-0000-0000-000000000004"
B1="bbbbbbbb-0000-0000-0000-000000000001"

cat > "${WORK}/fixture/workspaces.json" <<EOF
{
  "count": 4,
  "workspaces": [
    {"id": "${OLD1}", "name": "alt-laeuft", "owner_name": "schueler1",
     "template_name": "python", "created_at": "2026-11-01T10:00:00Z",
     "latest_build": {"id": "${B1}", "status": "running"}, "next_start_at": null},
    {"id": "${OLD2}", "name": "alt-gestoppt", "owner_name": "schueler2",
     "template_name": "sql", "created_at": "2026-11-02T10:00:00Z",
     "latest_build": {"id": "bbbbbbbb-0000-0000-0000-000000000002", "status": "stopped"},
     "next_start_at": "2026-12-08T09:00:00Z"},
    {"id": "${NEW1}", "name": "klausur-neu", "owner_name": "schueler3",
     "template_name": "python", "created_at": "2026-12-08T07:30:00Z",
     "latest_build": {"id": "bbbbbbbb-0000-0000-0000-000000000003", "status": "running"},
     "next_start_at": null},
    {"id": "${BAD1}", "name": "alt-fehler", "owner_name": "schueler4",
     "template_name": "java", "created_at": "2026-11-03T10:00:00Z",
     "latest_build": {"id": "bbbbbbbb-0000-0000-0000-000000000004", "status": "failed"},
     "next_start_at": null}
  ]
}
EOF

cat > "${WORK}/fixture/audit.json" <<EOF
{
  "count": 4,
  "audit_logs": [
    {"id": "eeeeeeee-0000-0000-0000-000000000004",
     "time": "2026-12-08T08:06:00Z", "ip": "10.16.1.30",
     "user_agent": "Mozilla/5.0 (X11; Linux x86_64)",
     "user": {"username": "schueler1"},
     "additional_fields": {"workspace_id": "${OLD1}", "workspace_name": "alt-laeuft",
       "build_reason": "initiator", "build_number": "2"}},
    {"id": "eeeeeeee-0000-0000-0000-000000000003",
     "time": "2026-12-08T09:05:00.123456+01:00", "ip": "10.16.1.21",
     "user_agent": "",
     "user": {"username": "schueler2"},
     "additional_fields": {"workspace_id": "${OLD2}", "workspace_name": "alt-gestoppt",
       "build_reason": "initiator", "build_number": "7"}},
    {"id": "eeeeeeee-0000-0000-0000-000000000002",
     "time": "2026-12-08T08:04:00Z", "ip": "10.16.1.22", "user_agent": "curl/8",
     "user": {"username": "schueler3"},
     "additional_fields": {"workspace_id": "${NEW1}", "workspace_name": "klausur-neu",
       "build_reason": "initiator", "build_number": "1"}},
    {"id": "eeeeeeee-0000-0000-0000-000000000001",
     "time": "2026-12-08T07:00:00Z", "ip": "10.16.1.23", "user_agent": "curl/8",
     "user": {"username": "schueler2"},
     "additional_fields": {"workspace_id": "${OLD2}", "workspace_name": "alt-gestoppt",
       "build_reason": "initiator", "build_number": "6"}}
  ]
}
EOF

printf '%s\t%s\t%s\t%s\t%s\n' "${OLD1}" "alt-laeuft" "schueler1" "python" "2026-11-01T10:00:00Z" > "${WORK}/old1.tsv"
printf '%s\t%s\t%s\t%s\t%s\n' "${OLD2}" "alt-gestoppt" "schueler2" "sql" "2026-11-02T10:00:00Z" > "${WORK}/old2.tsv"
cat "${WORK}/old1.tsv" "${WORK}/old2.tsv" > "${WORK}/both.tsv"

cat > "${WORK}/bin/curl" <<'FAKE'
#!/bin/bash
url=${!#}
printf '%s\n' "$*" >> "${CALLS:-/dev/null}"
case "$url" in
  */api/v2/users/me) printf '{"username":"%s"}\n' "${SELF:-maximilian}" ;;
  */api/v2/workspaces\?*)
    [ "${WORKSPACES_DOWN:-0}" = 0 ] || exit 22
    if [ "${EMPTY_PAGE:-}" = workspaces ]; then echo '{"count":1,"workspaces":[]}'; exit; fi
    cat "${FIXTURE}/workspaces.json"
    ;;
  */api/v2/workspaces/*/builds) echo '{"id":"cccccccc-0000-0000-0000-000000000001"}' ;;
  */api/v2/audit*)
    [ "${AUDIT_DOWN:-0}" = 0 ] || exit 22
    if [ "${EMPTY_PAGE:-}" = audit ]; then echo '{"count":1,"audit_logs":[]}'; exit; fi
    if [ "${BAD_DATE:-0}" = 1 ]; then
      jq '.audit_logs[2].time = "ungültig"' "$FIXTURE/audit.json"
    elif [ "${AUDIT_RETRY:-0}" = 0 ]; then
      cat "${FIXTURE}/audit.json"
    elif [[ "$*" == *offset=0* ]]; then
      jq '{count: 2, audit_logs: [.audit_logs[0]]}' "${FIXTURE}/audit.json"
    elif [ "$(grep -c 'offset=1' "${CALLS}" || true)" -eq 1 ]; then
      exit 22
    else
      jq '{count: 2, audit_logs: [.audit_logs[1]]}' "${FIXTURE}/audit.json"
    fi
    ;;
  *) exit 99 ;;
esac
FAKE
chmod +x "${WORK}/bin/curl"
cat > "${WORK}/bin/sleep" <<'FAKE'
#!/bin/bash
[ "$(grep -c '/api/v2/audit' "${CALLS}" || true)" -lt 4 ] || exit 75
FAKE
chmod +x "${WORK}/bin/sleep"
: > "${WORK}/calls"

run_tool() {
  PATH="${WORK}/bin:${PATH}" \
    FIXTURE="${WORK}/fixture" CALLS="${WORK}/calls" \
    CODER_URL="https://example.invalid" CODER_SESSION_TOKEN="test-token" \
    CODER_CONFIG_DIR="${WORK}/no-login" \
    bash "${TOOL}" "$@"
}

# --- snapshot ---------------------------------------------------------------
OUT="${WORK}/out.txt"
if run_tool snapshot --out "${WORK}/base.tsv" > "${OUT}" 2>&1; then
  pass "snapshot läuft durch"
else
  fail "snapshot bricht ab: $(head -3 "${OUT}")"
fi
[ "$(wc -l < "${WORK}/base.tsv")" -eq 4 ] \
  && pass "snapshot enthält alle 4 Workspaces" \
  || fail "snapshot-Zeilen: $(wc -l < "${WORK}/base.tsv")"
[ "$(stat -c %a "${WORK}/base.tsv")" = "600" ] \
  && pass "snapshot ist Modus 600" \
  || fail "snapshot-Modus: $(stat -c %a "${WORK}/base.tsv")"
grep -q "${OLD1}" "${WORK}/base.tsv" && pass "snapshot enthält Workspace-ID" \
  || fail "snapshot ohne Workspace-ID"

RC=0
run_tool snapshot --out "${WORK}/base.tsv" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'existiert bereits' "${OUT}" \
  && pass "snapshot überschreibt nicht" \
  || fail "snapshot überschreibt oder meldet nicht (rc=${RC})"

# --- status -----------------------------------------------------------------
run_tool status --baseline "${WORK}/old2.tsv" > "${OUT}" 2>&1
grep -q 'AUTOSTART alt-gestoppt' "${OUT}" && pass "status zeigt Autostart" \
  || fail "Autostart fehlt: $(cat "${OUT}")"
grep -q 'Alte Workspaces: 1, davon laufend/startend: 0, mit Autostart: 1' "${OUT}" \
  && pass "status zählt Altbestand und Autostart" \
  || fail "status-Zählung falsch: $(grep 'Alte Workspaces' "${OUT}")"

run_tool status --baseline "${WORK}/both.tsv" > "${OUT}" 2>&1
grep -q 'LAEUFT   alt-laeuft' "${OUT}" && pass "status findet laufenden Alt-Workspace" \
  || fail "laufender Alt-Workspace fehlt"
if grep -q 'klausur-neu\|alt-fehler' "${OUT}"; then
  fail "status meldet neuen oder fehlerhaften Workspace"
else
  pass "status ignoriert neuen und fehlerhaften Workspace"
fi
grep -q 'Alte Workspaces: 2, davon laufend/startend: 1, mit Autostart: 1' "${OUT}" \
  && pass "status zählt beide Alt-Workspaces" \
  || fail "status-Zählung: $(grep 'Alte Workspaces' "${OUT}")"

# --- watch: Alarm -----------------------------------------------------------
RC=0
run_tool watch --once --baseline "${WORK}/old2.tsv" --since 2026-12-08T08:00:00Z \
  > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 1 ] && pass "watch --once meldet Alarm mit Exit 1" \
  || fail "watch --once Exit: ${RC}"
grep -q 'ALARM .*Start eines alten Workspace' "${OUT}" && pass "watch meldet Start" \
  || fail "Start-Alarm fehlt: $(cat "${OUT}")"
grep -q 'Workspace: alt-gestoppt (sql, Besitzer: schueler2)' "${OUT}" \
  && pass "Alarm nennt Workspace, Template und Besitzer" \
  || fail "Workspace-Daten im Alarm fehlen"
grep -q 'Konto: schueler2  IP: 10.16.1.21  Grund: initiator  Build: 7' "${OUT}" \
  && pass "Alarm nennt Konto, IP und Build" \
  || fail "Konto/IP im Alarm fehlen: $(grep 'Konto:' "${OUT}")"
if grep -q 'User-Agent:' "${OUT}"; then
  fail "leerer User-Agent verschiebt die Felder"
else
  pass "leerer User-Agent bleibt leer"
fi
if grep -q 'klausur-neu' "${OUT}"; then
  fail "Alarm für neuen Workspace"
else
  pass "neuer Workspace löst keinen Alarm aus"
fi
if grep -q 'Build: 6' "${OUT}"; then
  fail "Start vor --since wird gemeldet"
else
  pass "Start vor --since wird ignoriert"
fi

# --- watch: kein Alarm ------------------------------------------------------
RC=0
run_tool watch --once --baseline "${WORK}/old2.tsv" --since 2026-12-08T08:06:00Z \
  > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && ! grep -q 'ALARM' "${OUT}" \
  && pass "watch ohne Ereignis: Exit 0, kein Alarm" \
  || fail "watch ohne Ereignis: rc=${RC}, $(cat "${OUT}")"

RC=0
BAD_DATE=1 run_tool watch --once --baseline "$WORK/old2.tsv" --since 2026-12-08T08:00:00Z \
  > "$OUT" 2>&1 || RC=$?
[ "$RC" -eq 2 ] && ! grep -q 'ALARM' "$OUT" \
  && pass "Ungültige Zeit verwirft die ganze Seite statt Ereignisse falsch zuzuordnen" \
  || fail "Seitenfehler bei ungültiger Zeit nicht erkannt"

RC=0
AUDIT_DOWN=1 run_tool watch --once --baseline "${WORK}/old2.tsv" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 2 ] && grep -q 'Audit-Log nicht abrufbar' "${OUT}" \
  && pass "watch --once meldet Audit-Ausfall mit Exit 2" \
  || fail "Audit-Ausfall: rc=${RC}"

RC=0
WORKSPACES_DOWN=1 run_tool watch --once --baseline "${WORK}/old2.tsv" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 2 ] && grep -q 'Workspace-Status nicht abrufbar' "${OUT}" \
  && pass "watch --once meldet Status-Ausfall mit Exit 2" \
  || fail "Status-Ausfall: rc=${RC}"

for page in audit workspaces; do
  RC=0
  EMPTY_PAGE="$page" run_tool watch --once --baseline "$WORK/old2.tsv" --since 2026-12-08T08:06:00Z \
    > "$OUT" 2>&1 || RC=$?
  [ "$RC" -eq 2 ] && pass "$page: leere Seite trotz ausstehender Treffer meldet Abfragefehler" \
    || fail "$page: unvollständiges Ergebnis wurde akzeptiert"
done

: > "${WORK}/calls"
RC=0
AUDIT_RETRY=1 run_tool watch --baseline "${WORK}/both.tsv" --since 2026-12-08T08:00:00Z \
  > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 75 ] && grep -q 'Audit-Log nicht abrufbar' "${OUT}" \
  && [ "$(grep -c 'Build: 2' "${OUT}" || true)" -eq 1 ] \
  && [ "$(grep -c 'Build: 7' "${OUT}" || true)" -eq 1 ] \
  && pass "Seitenfehler: ältere Starts werden nachgeholt, bereits gemeldete nicht wiederholt" \
  || fail "Seitenfehler: Start fehlt oder wurde doppelt gemeldet"

RC=0
run_tool watch --once --baseline "${WORK}/old2.tsv" --since 2026-12-08T08:00:00Z \
  --ignore-user schueler2 > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 0 ] && ! grep -q 'ALARM' "${OUT}" \
  && pass "--ignore-user unterdrückt den Alarm" \
  || fail "--ignore-user wirkt nicht: rc=${RC}"

RC=0
run_tool watch --once --baseline "${WORK}/old2.tsv" --since 2026-12-08T08:00:00Z \
  --ignore-user anderes-konto > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 1 ] && grep -q 'ALARM' "${OUT}" \
  && pass "--ignore-user eines anderen Kontos unterdrückt nichts" \
  || fail "--ignore-user eines anderen Kontos: rc=${RC}"

# --- watch: laufender Alt-Workspace -----------------------------------------
RC=0
run_tool watch --once --baseline "${WORK}/old1.tsv" --since 2026-12-08T08:00:00Z \
  > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 1 ] && grep -q 'Alter Workspace läuft bereits: alt-laeuft' "${OUT}" \
  && pass "watch meldet bereits laufenden Alt-Workspace" \
  || fail "laufender Alt-Workspace wird nicht gemeldet"
grep -q 'User-Agent: Mozilla/5.0 (X11; Linux x86_64)' "${OUT}" \
  && pass "Alarm nennt den User-Agent" \
  || fail "User-Agent im Alarm fehlt"

# --- watch: Logdatei --------------------------------------------------------
RC=0
run_tool watch --once --baseline "${WORK}/old2.tsv" --since 2026-12-08T08:00:00Z \
  --log "${WORK}/watch.log" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -eq 1 ] && grep -q 'schueler2' "${WORK}/watch.log" \
  && [ "$(stat -c %a "${WORK}/watch.log")" = "600" ] \
  && pass "Alarm landet Modus 600 im Log" \
  || fail "Logdatei fehlt/falsch (rc=${RC})"

# --- stop -------------------------------------------------------------------
: > "${WORK}/calls"
if run_tool stop --baseline "${WORK}/both.tsv" > "${OUT}" 2>&1; then
  pass "stop-Trockenlauf läuft durch"
else
  fail "stop-Trockenlauf bricht ab: $(cat "${OUT}")"
fi
grep -q 'alt-laeuft' "${OUT}" && pass "stop zeigt laufenden Alt-Workspace" \
  || fail "stop zeigt alt-laeuft nicht"
if grep -q 'alt-gestoppt\|klausur-neu' "${OUT}"; then
  fail "stop zeigt gestoppten oder neuen Workspace"
else
  pass "stop überspringt gestoppte und neue Workspaces"
fi
if grep -q 'POST' "${WORK}/calls"; then
  fail "stop-Trockenlauf sendet POST"
else
  pass "stop-Trockenlauf ist lesend"
fi

: > "${WORK}/calls"
if run_tool stop --baseline "${WORK}/both.tsv" --apply > "${OUT}" 2>&1; then
  pass "stop --apply läuft durch"
else
  fail "stop --apply bricht ab: $(cat "${OUT}")"
fi
[ "$(grep -c 'POST' "${WORK}/calls" || true)" -eq 1 ] \
  && pass "stop --apply stoppt genau einen Workspace" \
  || fail "POST-Anzahl: $(grep -c 'POST' "${WORK}/calls" || true)"
grep -q "/workspaces/${OLD1}/builds" "${WORK}/calls" \
  && pass "stop --apply trifft den laufenden Alt-Workspace" \
  || fail "stop --apply trifft den falschen Workspace"

: > "${WORK}/calls"
SELF=schueler1 run_tool stop --baseline "${WORK}/both.tsv" --apply > "${OUT}" 2>&1
grep -q 'eigenes Konto' "${OUT}" && pass "stop schützt das eigene Konto" \
  || fail "eigenes Konto wird nicht geschützt: $(cat "${OUT}")"
if grep -q 'POST' "${WORK}/calls"; then
  fail "stop stoppt trotz eigenem Konto"
else
  pass "stop sendet für das eigene Konto keinen POST"
fi

: > "${WORK}/calls"
SELF=schueler1 run_tool stop --baseline "${WORK}/both.tsv" --apply --include-self \
  > "${OUT}" 2>&1
[ "$(grep -c 'POST' "${WORK}/calls" || true)" -eq 1 ] \
  && pass "--include-self hebt den Schutz auf" \
  || fail "--include-self wirkt nicht"

# --- Fehlerfälle ------------------------------------------------------------
RC=0
run_tool watch --once --baseline "${WORK}/fehlt.tsv" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'Baseline nicht lesbar' "${OUT}" \
  && pass "fehlende Baseline wird abgewiesen" \
  || fail "fehlende Baseline: rc=${RC}"

printf 'kein-uuid\tx\ty\tz\t2026-01-01T00:00:00Z\n' > "${WORK}/bad.tsv"
RC=0
run_tool status --baseline "${WORK}/bad.tsv" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'ungültige Workspace-ID' "${OUT}" \
  && pass "ungültige ID wird abgewiesen" \
  || fail "ungültige ID: rc=${RC}"

RC=0
run_tool watch --once --baseline "${WORK}/old2.tsv" --interval 1 > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -ne 0 ] && grep -q -- '--interval' "${OUT}" \
  && pass "zu kleines Intervall wird abgewiesen" \
  || fail "Intervallprüfung: rc=${RC}"

RC=0
env -u CODER_SESSION_TOKEN \
  PATH="${WORK}/bin:${PATH}" FIXTURE="${WORK}/fixture" CALLS="${WORK}/calls" \
  CODER_URL="https://example.invalid" CODER_CONFIG_DIR="${WORK}/no-login" \
  bash "${TOOL}" status --baseline "${WORK}/old2.tsv" > "${OUT}" 2>&1 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'kein Token' "${OUT}" \
  && pass "fehlender Token bricht vor dem API-Aufruf ab" \
  || fail "Tokenprüfung: rc=${RC}, $(head -2 "${OUT}")"

run_tool --help > "${OUT}" 2>&1
grep -q 'snapshot' "${OUT}" && grep -q 'watch' "${OUT}" && grep -q 'stop' "${OUT}" \
  && pass "Hilfe nennt alle Befehle" \
  || fail "Hilfe unvollständig"

if [ "${FAIL}" -eq 0 ]; then
  echo "T-EXAM-WORKSPACES: ALLE PRUEFUNGEN BESTANDEN"
fi
exit "${FAIL}"
