#!/bin/bash
# Nur erfundene Daten, Offline-API-Fixtures. Freitext darf nie geteilt werden.
set -euo pipefail
FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="$REPO_ROOT/tools/diagnose.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/fixture"

cat > "$WORK/fixture/workspaces.json" <<'EOF'
[
  {"id":"aaaaaaaa-1111-2222-3333-444444444444","name":"xy","owner_name":"abc",
   "owner_id":"bbbbbbbb-1111-2222-3333-444444444444","template_name":"sql",
   "latest_build":{"id":"cccccccc-1111-2222-3333-444444444444","status":"failed",
     "transition":"start","created_at":"2026-01-01T10:00:00Z",
     "job":{"error":"pull access denied for workspace xy owned by abc; abc@example.invalid /home/abc; arbitrary-private-text"}}},
  {"id":"dddddddd-1111-2222-3333-444444444444","name":"fixture-workspace",
   "owner_name":"fixture-owner","owner_id":"eeeeeeee-1111-2222-3333-444444444444",
   "template_name":"python","latest_build":{"id":"ffffffff-1111-2222-3333-444444444444",
     "status":"stopped","transition":"stop","created_at":"2026-01-01T11:00:00Z","job":{"error":null}}}
]
EOF
cat > "$WORK/fixture/jobs.json" <<'EOF'
[
  {"id":"11111111-1111-2222-3333-444444444444","created_at":"2026-01-01T10:00:00Z",
   "started_at":"2026-01-01T10:00:02Z","completed_at":"2026-01-01T10:01:05Z",
   "status":"failed","type":"workspace_build",
   "error":"terraform apply: exit status 1 for xy owned by abc; arbitrary-private-text",
   "metadata":{"template_name":"sql","workspace_id":"aaaaaaaa-1111-2222-3333-444444444444",
     "workspace_name":"xy","workspace_build_transition":"start"}},
  {"id":"22222222-1111-2222-3333-444444444444","created_at":"2026-01-01T11:00:00Z",
   "started_at":null,"completed_at":null,"status":"pending","type":"workspace_build","error":null,
   "metadata":{"template_name":"python","workspace_id":"dddddddd-1111-2222-3333-444444444444",
     "workspace_name":"fixture-workspace","workspace_build_transition":"start"}}
]
EOF
# Nur created_at anheben, damit das Zeitfenster nicht nach einem Monat abläuft.
jq --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" 'map(.created_at = $now)' \
  "$WORK/fixture/jobs.json" > "$WORK/jobs.tmp"
mv "$WORK/jobs.tmp" "$WORK/fixture/jobs.json"
OUT="$WORK/out.txt"
if CODER_URL='https://fixture-user:fixture-password@example.invalid:8443/fixture-path?fixture-query=fixture-token#fixture-fragment' \
  bash "$TOOL" --from-json "$WORK/fixture" --since 08h > "$OUT"; then
  pass "Offline-Diagnose läuft ohne Server durch"
else
  fail "Offline-Diagnose scheitert"
fi
for private in 'workspace xy' 'owned by abc' 'arbitrary-private-text' 'example.invalid /home' 'fixture-owner'; do
  if grep -qF "$private" "$OUT"; then
    fail "freie Fehlertexte oder Namen gelangen in die teilbare Ausgabe"
  else
    pass "private Fixture-Fragmente bleiben lokal"
  fi
done
if grep -Fxq -- '- Server: https://example.invalid:8443' "$OUT" \
    && ! grep -Eq 'fixture-(user|password|path|query|token|fragment)' "$OUT"; then
  pass "Diagnose zeigt nur Serverursprung, ohne Zugangsdaten oder URL-Parameter"
else
  fail "Server-URL ist nicht bereinigt"
fi
for expected in ws-aaaaaaaa image_pull terraform_apply 'failed: 1' 'pending: 1' workspace_build 63s; do
  if grep -qF "$expected" "$OUT"; then
    pass "technische Diagnose enthält $expected"
  else
    fail "technische Diagnose enthält $expected nicht"
  fi
done
if bash "$TOOL" --since 30 > /dev/null 2>&1; then
  fail "ungültiges Zeitfenster wird akzeptiert"
else
  pass "ungültiges Zeitfenster wird abgelehnt"
fi
if bash "$TOOL" --from-json "$WORK/missing" > /dev/null 2>&1; then
  fail "fehlendes Fixture wird akzeptiert"
else
  pass "fehlendes Fixture wird abgelehnt"
fi
cat > "$WORK/coder" <<'EOF'
#!/bin/bash
case "$1" in
  list) echo '[]' ;;
  provisioner) echo "${EMPTY_MESSAGE-No provisioner jobs found}" ;;
esac
EOF
ln -s /bin/false "$WORK/curl"
chmod +x "$WORK/coder"
export PATH="$WORK:$PATH" CODER_URL=https://example.invalid CODER_SESSION_TOKEN=synthetic
if bash "$TOOL" > "$OUT" && grep -q 'failed im Zeitfenster: 0' "$OUT"; then
  pass "Coder-Klartext für eine leere Jobliste ergibt eine leere Diagnose"
else
  fail "Diagnose scheitert vor dem ersten Provisioner-Job"
fi
if EMPTY_MESSAGE='' bash "$TOOL" > "$OUT" 2>&1; then
  fail "Ausgebliebene CLI-Antwort gilt als leere Jobliste"
else
  pass "Ausgebliebene CLI-Antwort bricht die Diagnose ab"
fi
exit "$FAIL"
