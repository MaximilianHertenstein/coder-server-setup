#!/bin/bash
# Root-Guard + Wartungs-Lock (Lock am Deskriptor 8 statt coproc-Wächter).
# Geprueft:
#   - der Guard steht vor der ersten Systemaenderung (Zeilenreihenfolge)
#   - der alte coproc-Wächter ist weg, der fd-Lock ist da
#   - ohne root bricht der echte Aufruf VOR Schritt 1 ab (nur wenn die
#     Tests selbst nicht als root laufen – sonst wuerde das Skript echt
#     ausgefuehrt und duerfte nicht gestartet werden)
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"

# Aufruf-Kontrakt: die Doku ruft "sudo ./setup-coder.sh" auf – ohne Exec-Bit
# im Repo scheitert jeder frische Clone mit Permission denied (RC 126).
[ -x "${SETUP}" ] && pass "setup-coder.sh ist im Repo ausfuehrbar (Doku: sudo ./setup-coder.sh)" \
  || fail "Exec-Bit von setup-coder.sh fehlt (100644 statt 100755)"

GUARD='if [ "$(id -u)" -ne 0 ]; then'
n="$(grep -cF "${GUARD}" "${SETUP}" || true)"
[ "${n}" -eq 1 ] && pass "Guard-Anker genau einmal" || fail "Guard-Anker-Anzahl=${n} (erwartet 1)"

# fd-Lock vorhanden (die Stelle selbst mehrfach: die Wartungsskripte nutzen
# dieselbe Idiom), coproc-Wächter weg, Lock-Datei weiter root:root 600.
for anchor in 'exec 8>>/opt/coder/.maintenance.lock' 'flock -w 300 8'; do
  n="$(grep -cF "${anchor}" "${SETUP}" || true)"
  [ "${n}" -ge 1 ] && pass "fd-Lock vorhanden (${n}x): ${anchor}" || fail "fd-Lock fehlt: ${anchor}"
done
n="$(grep -cF 'chown root:root /opt/coder/.maintenance.lock' "${SETUP}" || true)"
[ "${n}" -ge 1 ] && pass "Lock-Datei wird root:root angelegt (${n}x, Setup-Block inkl.)" \
  || fail "Lock-Datei-Anlage fehlt"

line() { grep -nF "$1" "${SETUP}" | head -n1 | cut -d: -f1; }
LG="$(line "${GUARD}")"
for after in 'exec 8>>/opt/coder/.maintenance.lock' 'mkdir -p /opt/coder' 'apt_install ca-certificates curl'; do
  LA="$(line "${after}")"
  [ -n "${LG}" ] && [ -n "${LA}" ] && [ "${LG}" -lt "${LA}" ] \
    && pass "Guard steht vor der ersten Aenderung (Z.${LG} < Z.${LA}: ${after})" \
    || fail "Guard nicht vor: ${after} (Guard=${LG} Ziel=${LA})"
done

grep -qF 'coproc SETUP_LOCKER' "${SETUP}" \
  && fail "alter coproc-Wächter ist noch im Code" || pass "kein coproc-Wächter mehr"
grep -qF 'CODER_MAINTENANCE_LOCK_HELD=1' "${SETUP}" \
  && pass "Lock-Flag wird weitergesetzt (Wartungsskripte ueberspringen ihren Lock)" \
  || fail "CODER_MAINTENANCE_LOCK_HELD fehlt"

if [ "$(id -u)" -eq 0 ]; then
  echo "INFO: Tests laufen als root – Ausfuehrungsprobe uebersprungen (Guard-Probe nur strukturell)"
else
  OUT="$(bash "${SETUP}" 2>&1)" && RC=0 || RC=$?
  [ "${RC}" = 1 ] && pass "Aufruf ohne root: Exit 1" || fail "Aufruf ohne root: rc=${RC} (erwartet 1)"
  printf '%s' "${OUT}" | grep -qF "muss als root laufen" \
    && pass "Klartext-Meldung im Abbruch" || fail "Guard-Meldung fehlt: ${OUT}"
  printf '%s' "${OUT}" | grep -qF "[1/10]" \
    && fail "Skript ist über Schritt 1 hinausgekommen (Guard greift zu spaet)" \
    || pass "Abbruch vor Schritt 1"
fi

# Sicherheitsregressionen nur mit extrahiertem Code und Fakes.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin"
cat > "$WORK/bin/apt-get" <<'FAKE'
#!/bin/bash
printf '%s\n' "$@" > "$APT_ARGS"
FAKE
chmod +x "$WORK/bin/apt-get"
awk '/^apt_install\(\)/{f=1} f{print} f&&/^}/{exit}' "$SETUP" > "$WORK/apt.sh"
if PATH="$WORK/bin:$PATH" APT_ARGS="$WORK/apt.args" bash -c '
  retry3() { "$@"; }
  source "$1"
  apt_install --no-upgrade docker-ce containerd.io
' _ "$WORK/apt.sh"; then
  # Nicht nur den Helfer testen: auch der echte Docker-Aufruf muss sperren.
  if grep -qE '^apt_install --no-upgrade docker-ce .*containerd.io' "$SETUP"; then
    pass "Docker-Erstinstallation erlaubt, implizite Engine-Upgrades gesperrt"
  else
    fail "normaler Setup-Lauf kann Docker/containerd aktualisieren"
  fi
else
  fail "APT-Helfer mit Fake fehlgeschlagen"
fi

# Ein fehlgeschlagener Abruf darf die nächste APT-Aktualisierung nicht blockieren.
sed -n '/^MANAGED_TMP=$(mktemp \/etc\/apt\/keyrings/,/^MANAGED_TMP=""$/p' "$SETUP" |
  sed "s|/etc/apt/keyrings|$WORK|g" > "$WORK/key.sh"
for scenario in partial extra valid; do
  echo original > "$WORK/docker.gpg"
  SCENARIO="$scenario" bash -euo pipefail -c '
    curl() { echo neu; [ "$SCENARIO" != partial ]; }
    gpg() {
      if [ "$2" = --dearmor ]; then cat; return; fi
      echo "pub:::::::::"
      echo "fpr:::::::::9DC858229FC7DD38854AE2D88D81803C0EBFCD88:"
      echo "sub:::::::::"
      echo "fpr:::::::::SUBKEY:"
      if [ "$SCENARIO" = extra ]; then echo "pub:::::::::"; echo "fpr:::::::::OTHER:"; fi
    }
    source "$1"
  ' _ "$WORK/key.sh" 2>/dev/null && rc=0 || rc=$?
  if [[ $scenario == valid && $rc == 0 && $(<"$WORK/docker.gpg") == neu ]] ||
     [[ $scenario != valid && $rc != 0 && $(<"$WORK/docker.gpg") == original ]]; then
    pass "APT-Schlüssel: $scenario"
  else
    fail "APT-Schlüssel: $scenario"
  fi
done

awk '/^check_coder_downgrade\(\)/{f=1} f{print} f&&/^}/{exit}' "$SETUP" > "$WORK/version.sh"
if [ -s "$WORK/version.sh" ]; then
  printf 'CODER_VERSION=v2.38.11\n' > "$WORK/versions.env"
  if VERSIONS_FILE="$WORK/versions.env" CODER_VERSION=v2.37.1 CODER_ALLOW_DOWNGRADE='' \
      bash -c 'source "$1"; check_coder_downgrade' _ "$WORK/version.sh" > /dev/null 2>&1; then
    fail "ältere Coder-Version wird akzeptiert"
  else
    pass "ältere Coder-Version wird abgelehnt"
  fi
  if VERSIONS_FILE="$WORK/versions.env" CODER_VERSION=v2.37.1 CODER_ALLOW_DOWNGRADE=yes \
      bash -c 'source "$1"; check_coder_downgrade' _ "$WORK/version.sh" > /dev/null 2>&1; then
    pass "bewusster Rollback bleibt ausdrücklich möglich"
  else
    fail "freigegebener Rollback wird abgelehnt"
  fi
  if VERSIONS_FILE="$WORK/versions.env" CODER_VERSION=v2.39.0 \
      bash -c 'source "$1"; check_coder_downgrade' _ "$WORK/version.sh"; then
    pass "Upgrade bleibt möglich"
  else
    fail "Upgrade wird abgelehnt"
  fi
else
  fail "erneut aufrufbare Downgrade-Prüfung fehlt"
fi
if awk '/^export CODER_MAINTENANCE_LOCK_HELD=1/{f=1;next} f&&/^check_coder_downgrade$/{ok=1} f&&/^retry3 apt-get update/{exit} END{exit !ok}' "$SETUP"; then
  pass "Versionsstand wird unter gehaltenem Wartungs-Lock erneut geprüft"
else
  fail "Downgrade-Prüfung unter dem Wartungs-Lock fehlt"
fi

# Compose kann Coder bereits gestartet haben, bevor ein anderer Dienst scheitert.
awk '/^# A2: Compose\/Caddyfile\/Prometheus/{f=1} f&&/^# A2\/C4: Reload/{exit} f{print}' "$SETUP" > "$WORK/start.sh"
printf 'CODER_VERSION=v2.37.1\n' > "$WORK/versions.env"
VERSIONS_FILE="$WORK/versions.env" CODER_VERSION=v2.38.11 bash -c '
  set -euo pipefail
  install() { :; }
  write_managed() { cat > "$1"; }
  docker() { return 42; }
  source "$1"
' _ "$WORK/start.sh" > /dev/null 2>&1 && rc=0 || rc=$?
if [ "$rc" -eq 42 ] && grep -qx 'CODER_VERSION=v2.38.11' "$WORK/versions.env"; then
  pass "möglicherweise migrierende Version bleibt nach fehlgeschlagenem Compose-Start markiert"
else
  fail "fehlgeschlagener Compose-Start lässt alte Versionsmarkierung zurück"
fi

# Eine gestörte Inventur darf weder das Backup umgehen noch die Version markieren.
awk '/^PG_VOLUME_NEW=true$/{f=1} f&&/^# A2\/C4: Reload/{exit} f{print}' "$SETUP" > "$WORK/start-with-inventory.sh"
printf 'CODER_VERSION=v2.37.1\n' > "$WORK/versions.env"
VERSIONS_FILE="$WORK/versions.env" CODER_VERSION=v2.38.11 bash -c '
  set -euo pipefail
  source "$2"
  write_managed() { cat > "$1"; }
  docker() {
    if [ "$1 $2" = "volume ls" ]; then return 42; fi
    printf "unerwarteter Docker-Aufruf\n"
  }
  source "$1"
' _ "$WORK/start-with-inventory.sh" "$REPO_ROOT/scripts/lib/compose-volumes.sh" > "$WORK/inventory.out" 2>&1 && rc=0 || rc=$?
if [ "$rc" -eq 1 ] && grep -q 'DB-Volume nicht prüfbar' "$WORK/inventory.out" \
    && ! grep -q 'unerwarteter Docker-Aufruf' "$WORK/inventory.out" \
    && grep -qx 'CODER_VERSION=v2.37.1' "$WORK/versions.env"; then
  pass "Inventurfehler stoppt den Lauf vor Versionsmarke und Compose"
else
  fail "Inventurfehler der Docker-Volumes wird als Erstlauf behandelt"
fi

if [ "${FAIL}" -eq 0 ]; then
  echo "T-ROOT-GUARD: ALLE PRUEFUNGEN BESTANDEN"
else
  echo "T-ROOT-GUARD: FEHLGESCHLAGEN"
fi
exit "${FAIL}"
