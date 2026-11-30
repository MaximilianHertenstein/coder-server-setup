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
[ "$N" -eq 12 ] && pass "zwölf Panels vorhanden" || fail "Panel-Anzahl: ${N} (erwartet 12)"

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

# --- Panels je Workspace (cAdvisor) ---------------------------------------
for title in "CPU-Drosselung je Workspace" "Arbeitsspeicher je Workspace" "CPU je Workspace"; do
  jq -e --arg t "$title" '.panels[] | select(.title == $t)' "${WORK}/dash.json" > /dev/null 2>&1 \
    && pass "Panel vorhanden: ${title}" \
    || fail "Panel fehlt: ${title}"
done

jq -e '.panels[] | select(.title == "CPU-Drosselung je Workspace")
       | .targets[0].expr | test("container_cpu_cfs_throttled_periods_total")' "${WORK}/dash.json" > /dev/null 2>&1 \
  && pass "Drosselungs-Panel fragt die CFS-Metrik ab" \
  || fail "Drosselungs-Panel fragt die CFS-Metrik nicht ab"

jq -e '.panels[] | select(.title == "Arbeitsspeicher je Workspace")
       | .targets[] | .expr | test("container_memory_working_set_bytes|container_spec_memory_limit_bytes")' "${WORK}/dash.json" > /dev/null 2>&1 \
  && pass "Speicher-Panel fragt Verbrauch und Limit ab" \
  || fail "Speicher-Panel fragt Verbrauch/Limit nicht ab"

NOJOB=$(jq -r '[.panels[] | select(.title | test("je Workspace$"))
                | select([.targets[].expr | contains("job=\"cadvisor\"")] | all | not)] | length' "${WORK}/dash.json")
[ "$NOJOB" -eq 0 ] \
  && pass "alle Workspace-Panels filtern auf job=cadvisor" \
  || fail "${NOJOB} Workspace-Panels ohne job=cadvisor"

# --- cAdvisor im Compose ---------------------------------------------------
awk '/^  cadvisor:$/{f=1} f&&/^  grafana:$/{exit} f' "${SETUP}" > "${WORK}/cadvisor.yml"
grep -q 'image: ghcr.io/google/cadvisor:\${CADVISOR_VERSION}' "${WORK}/cadvisor.yml" \
  && pass "cAdvisor-Image ist auf die Version gepinnt" \
  || fail "cAdvisor-Image fehlt oder ist nicht gepinnt"
grep -q 'container_name: coder-cadvisor' "${WORK}/cadvisor.yml" \
  && pass "cAdvisor-Container hat einen festen Namen" \
  || fail "container_name fehlt"
if grep -q '^    ports:' "${WORK}/cadvisor.yml"; then
  fail "cAdvisor veröffentlicht einen Port"
else
  pass "cAdvisor hat keinen veröffentlichten Port"
fi
grep -q "targets: \['cadvisor:8080'\]" "${SETUP}" \
  && pass "Prometheus scrapt cAdvisor" \
  || fail "Prometheus-Scrape für cAdvisor fehlt"

exit "${FAIL}"
