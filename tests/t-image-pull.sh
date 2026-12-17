#!/bin/bash
# Image-Pull-Timer: Skript, Units und das Verhalten des Pull-Skripts.
# Läuft ohne Docker und ohne Server: der Pull wird mit einem Fake-docker
# ausgeführt, geprüft werden Aufrufe und Rückgabewert.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# --- Skript aus dem Setup extrahieren -------------------------------------
awk '/pull-workspace-images.sh" 755/{f=1;next} f&&/^EOF$/{exit} f' "${SETUP}" > "${WORK}/pull.sh"
if [ -s "${WORK}/pull.sh" ]; then
  pass "Pull-Skript ist im Setup hinterlegt"
else
  fail "Pull-Skript fehlt im Setup"
fi
bash -n "${WORK}/pull.sh" 2>/dev/null \
  && pass "Pull-Skript ist syntaktisch gültig" \
  || fail "Pull-Skript hat Syntaxfehler"

if grep -q 'image prune -a' "${WORK}/pull.sh"; then
  fail "prune -a würde getaggte Images löschen"
else
  pass "kein prune -a (getaggte Images bleiben)"
fi

# --- Verhalten mit Fake-docker --------------------------------------------
mkdir -p "${WORK}/bin"
cat > "${WORK}/bin/docker" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "${DOCKER_CALLS}"
case "$1" in
  pull)
    if [ -n "${FAIL_IMAGE:-}" ] && [ "${3:-}" = "${FAIL_IMAGE}" ]; then
      echo "denied" >&2
      exit 1
    fi
    echo "sha256:deadbeef"
    exit 0
    ;;
esac
exit 0
EOF
chmod +x "${WORK}/bin/docker"

if PATH="${WORK}/bin:${PATH}" DOCKER_CALLS="${WORK}/calls" \
  bash "${WORK}/pull.sh" > "${WORK}/out" 2>&1; then
  pass "Pull-Lauf endet mit 0, wenn alle Images erreichbar sind"
else
  fail "Pull-Lauf endet mit Fehler trotz erreichbarer Images"
fi

templates=(sql python pandoc-typst html-css java cpp java-intellij)
for template in "${templates[@]}"; do
  grep -Fxq "pull -q ghcr.io/maximilianhertenstein/coder-${template}:latest" "${WORK}/calls" \
    && pass "Pull für ${template}:latest" || fail "Pull für ${template}:latest fehlt"
done
PULLS=$(grep -c '^pull ' "${WORK}/calls" || true)
[ "${PULLS}" -eq "${#templates[@]}" ] \
  && pass "genau ein Pull je Unterrichtsimage" || fail "Unerwartete Pull-Anzahl: $PULLS"

grep -q '^image prune -f$' "${WORK}/calls" \
  && pass "verwaiste Layer werden aufgeräumt" \
  || fail "image prune -f fehlt"

grep -q 'ok ghcr.io/maximilianhertenstein/coder-sql:latest' "${WORK}/out" \
  && pass "Erfolg wird protokolliert" \
  || fail "Erfolgszeile fehlt"

if PATH="${WORK}/bin:${PATH}" DOCKER_CALLS="${WORK}/calls2" \
  FAIL_IMAGE=ghcr.io/maximilianhertenstein/coder-python:latest \
  bash "${WORK}/pull.sh" > "${WORK}/out2" 2>&1; then
  fail "Pull-Lauf meldet Erfolg, obwohl ein Image scheitert"
else
  pass "Pull-Lauf endet mit 1, wenn ein Image scheitert"
fi
grep -q 'FEHLER ghcr.io/maximilianhertenstein/coder-python:latest' "${WORK}/out2" \
  && pass "Fehlschlag wird protokolliert" \
  || fail "Fehlerzeile fehlt"
grep -q 'ok ghcr.io/maximilianhertenstein/coder-java-intellij:latest' "${WORK}/out2" \
  && pass "nach fehlgeschlagenem Pull folgen die weiteren Images" || fail "Pull-Lauf bricht vorzeitig ab"

# --- Units und Einbindung im Setup ----------------------------------------
grep -q '^TimeoutStartSec=3600$' "${SETUP}" \
  && pass "Service hat ein Zeitlimit für große Images" \
  || fail "TimeoutStartSec fehlt"

grep -q 'append:/var/log/coder-image-pull.log' "${SETUP}" \
  && pass "Service schreibt ins Log" \
  || fail "Log-Ziel fehlt"

grep -q 'OnCalendar=\*-\*-\* 04:30:00' "${SETUP}" \
  && pass "Timer läuft täglich 04:30" \
  || fail "OnCalendar fehlt"

grep -q '^Persistent=true$' "${SETUP}" \
  && pass "Timer holt verpasste Läufe nach" \
  || fail "Persistent=true fehlt"

grep -q 'systemctl enable --now coder-image-pull.timer' "${SETUP}" \
  && pass "Setup aktiviert den Timer" \
  || fail "Setup aktiviert den Timer nicht"

grep -q 'is-enabled --quiet coder-image-pull.timer' "${SETUP}" \
  && pass "Setup prüft den Timer nach" \
  || fail "Setup prüft den Timer nicht"

grep -q '/var/log/coder-image-pull.log {' "${SETUP}" \
  && pass "Logrotate deckt das Pull-Log ab" \
  || fail "Logrotate für das Pull-Log fehlt"

exit "${FAIL}"
