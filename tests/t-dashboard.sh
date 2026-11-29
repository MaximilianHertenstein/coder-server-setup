#!/bin/bash
# Dashboard "Server-Last": JSON gültig, Panels vollständig, Uptime-Kachel
# vorhanden. Läuft ohne Grafana.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

awk '/server-load.json" 644 - <<.EOF./{f=1;next} f&&/^EOF$/{exit} f' "${SETUP}" > "${WORK}/dash.json"

if [ -s "${WORK}/dash.json" ]; then
  pass "Dashboard-JSON ist im Setup hinterlegt"
else
  fail "Dashboard-JSON fehlt im Setup"
fi

if jq -e . "${WORK}/dash.json" > /dev/null 2>&1; then
  pass "Dashboard-JSON ist gültig"
else
  fail "Dashboard-JSON ist ungültig"
fi

N=$(jq -r '.panels | length' "${WORK}/dash.json" 2>/dev/null || echo 0)
[ "$N" -eq 9 ] && pass "neun Panels vorhanden" || fail "Panel-Anzahl: ${N} (erwartet 9)"

jq -e '.panels[] | select(.title | test("^Uptime"))' "${WORK}/dash.json" > /dev/null 2>&1 \
  && pass "Uptime-Panel vorhanden" \
  || fail "Uptime-Panel fehlt"

jq -e '.panels[] | select(.targets[0].expr == "time() - node_boot_time_seconds")' "${WORK}/dash.json" > /dev/null 2>&1 \
  && pass "Uptime-Query ist korrekt" \
  || fail "Uptime-Query fehlt"

jq -e '.panels[] | select(.title | test("^Uptime")) | .fieldConfig.defaults.unit == "dtdurations"' "${WORK}/dash.json" > /dev/null 2>&1 \
  && pass "Uptime wird als Dauer dargestellt" \
  || fail "Einheit des Uptime-Panels fehlt"

MISSING=$(jq -r '[.panels[] | select(.datasource.uid != "coder-prometheus")] | length' "${WORK}/dash.json")
[ "$MISSING" -eq 0 ] \
  && pass "alle Panels nutzen die provisionierte Datasource" \
  || fail "${MISSING} Panels ohne Datasource coder-prometheus"

exit "${FAIL}"
