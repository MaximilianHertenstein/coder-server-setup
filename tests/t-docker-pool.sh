#!/bin/bash
# Docker-Adresspool: Validierung, Routenprüfung und jq-Merge aus setup-coder.sh.
# Prüft fehlenden, vorhandenen und ungültigen Pool ohne Docker/root.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
BLOCK="${WORK}/pool-block.sh"
OUT="${WORK}/out.txt"
RESULT="${WORK}/result.txt"
BIN="${WORK}/bin"
mkdir -p "${BIN}"

awk '/^# Adresspool validieren und ergänzen/{f=1}
     f && /^# GID der docker-Gruppe merken/{exit}
     f{print}' "${SETUP}" > "${BLOCK}"
[ -s "${BLOCK}" ] && pass "Pool-Block extrahiert" || fail "Pool-Block fehlt"
bash -n "${BLOCK}" && pass "Pool-Block syntaktisch gültig" || fail "Pool-Block-Syntax"
grep -qF 'DOCKER_ADDRESS_POOL_BASE:=198.18.0.0/16' "${SETUP}" \
  && pass "Default-Pool liegt außerhalb typischer Schulnetze (198.18.0.0/16)" \
  || fail "Default-Pool ist nicht 198.18.0.0/16"

cat > "${BIN}/ip" <<'FAKE'
#!/bin/bash
printf '%s\n' "${FAKE_ROUTES:-[]}"
FAKE
chmod +x "${BIN}/ip"

run_pool() {
  local daemon=$1 base=$2 size=$3
  rm -f "${RESULT}"
  (
    set -euo pipefail
    warn() { :; }
    export DAEMON_JSON="${daemon}"
    export PATH="${BIN}:${PATH}"
    export FAKE_ROUTES="${FAKE_ROUTES:-[]}"
    unset DOCKER_ADDRESS_POOL_BASE DOCKER_ADDRESS_POOL_SIZE
    if [ "${base}" != "-" ]; then
      export DOCKER_ADDRESS_POOL_BASE="${base}"
    fi
    if [ "${size}" != "-" ]; then
      export DOCKER_ADDRESS_POOL_SIZE="${size}"
    fi
    # shellcheck disable=SC2034 # Vom extrahierten Block gelesen.
    daemon_config=$(cat "${daemon}")
    DOCKER_DAEMON_CHANGED=0
    dockerd() { return 0; }
    docker() {
      [ "${DOCKER_UNAVAILABLE:-0}" -eq 0 ] || return 1
      case "$1" in
        ps) echo laufender-container ;;
        info) printf '%s\n' "${ACTIVE_POOL:-null}" ;;
        *) return 1 ;;
      esac
    }
    fail() { printf '%s\n' "$*"; }
    # shellcheck source=/dev/null
    . "${BLOCK}"
    printf '%s\n' "${DOCKER_DAEMON_CHANGED}" > "${RESULT}"
  ) > "${OUT}" 2>&1
}

LOGS='{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}'
DAEMON="${WORK}/daemon.json"
printf '%s\n' "${LOGS}" > "${DAEMON}"

RC=0
run_pool "${DAEMON}" 198.18.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "fehlender Pool: Lauf ok" || fail "fehlender Pool: rc=${RC} ($(cat "${OUT}"))"
[ "$(jq -r '.["default-address-pools"][0].base' "${DAEMON}")" = "198.18.0.0/16" ] \
  && pass "fehlender Pool wird ergänzt" || fail "Pool wurde nicht ergänzt"
[ "$(jq -r '.["default-address-pools"][0].size' "${DAEMON}")" = "24" ] \
  && pass "Pool-Größe 24 gesetzt" || fail "Pool-Größe falsch"
[ "$(cat "${RESULT}")" = "1" ] && grep -q 'nicht wie konfiguriert aktiv' "${OUT}" \
  && pass "Änderung meldet ausstehenden Docker-Neustart" \
  || fail "Änderungsmarker: $(cat "${RESULT}" 2>/dev/null || echo fehlt)"

RC=0
run_pool "${DAEMON}" 198.18.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "vorhandener Pool: Lauf ok" || fail "vorhandener Pool: rc=${RC} ($(cat "${OUT}"))"
[ "$(cat "${RESULT}")" = "0" ] \
  && pass "vorhandener Pool bleibt unverändert" || fail "vorhandener Pool wurde angefasst: $(cat "${RESULT}")"
grep -q 'nicht wie konfiguriert aktiv' "${OUT}" \
  && pass "ausstehender Neustart bleibt beim Wiederholungslauf sichtbar" || fail "falsches OK beim Wiederholungslauf"
ACTIVE_POOL='[{"Base":"198.18.0.0/16","Size":24}]' run_pool "${DAEMON}" 198.18.0.0/16 24
if grep -q 'nicht wie konfiguriert aktiv' "${OUT}"; then
  fail "aktiver Pool meldet ausstehenden Neustart"
else
  pass "aktiver Pool braucht keinen Neustart"
fi

DAEMON_OTHER="${WORK}/daemon-other.json"
printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"},"default-address-pools":[{"base":"10.202.0.0/16","size":24}]}' > "${DAEMON_OTHER}"
RC=0
run_pool "${DAEMON_OTHER}" - - || RC=$?
[ "${RC}" -eq 0 ] && pass "vorhandener Pool ohne Override: Lauf ok" \
  || fail "vorhandener Pool ohne Override: rc=${RC} ($(cat "${OUT}"))"
[ "$(jq -r '.["default-address-pools"][0].base' "${DAEMON_OTHER}")" = "10.202.0.0/16" ] \
  && pass "vorhandener Pool hat ohne Override Vorrang" \
  || fail "vorhandener Pool wurde überschrieben"

printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"},"default-address-pools":[{"base":"10.201.0.0/16","size":24}]}' > "${DAEMON_OTHER}"
RC=0
run_pool "${DAEMON_OTHER}" 198.18.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "expliziter Override: Lauf ok" \
  || fail "expliziter Override: rc=${RC} ($(cat "${OUT}"))"
[ "$(jq -r '.["default-address-pools"][0].base' "${DAEMON_OTHER}")" = "198.18.0.0/16" ] \
  && pass "expliziter Override ersetzt den alten Pool" \
  || fail "expliziter Override hat nicht ersetzt"
[ "$(cat "${RESULT}")" = "1" ] \
  && pass "Override wird als Änderung markiert" || fail "Override ohne Änderungsmarker"

printf '%s\n' '{"default-address-pools":[{"base":"10.202.0.0/16","size":25}]}' > "${DAEMON_OTHER}"
if run_pool "${DAEMON_OTHER}" 198.18.0.0/16 - &&
   jq -e '.["default-address-pools"] == [{base:"198.18.0.0/16",size:25}]' "${DAEMON_OTHER}" > /dev/null; then
  pass "Ein neuer Basisbereich übernimmt die vorhandene Subnetzgröße"
else
  fail "Basis-Override setzt die Subnetzgröße zurück oder schlägt fehl"
fi

printf '%s\n' '{"default-address-pools":[{"base":"10.202.0.0/16","size":25}]}' > "${DAEMON_OTHER}"
if run_pool "${DAEMON_OTHER}" - 24 &&
   jq -e '.["default-address-pools"] == [{base:"10.202.0.0/16",size:24}]' "${DAEMON_OTHER}" > /dev/null; then
  pass "Eine neue Subnetzgröße übernimmt den vorhandenen Basisbereich"
else
  fail "Größen-Override setzt den Basisbereich zurück oder schlägt fehl"
fi

RC=0
DOCKER_UNAVAILABLE=1 run_pool "${DAEMON_OTHER}" 198.18.0.0/16 24 || RC=$?
[ "${RC}" -eq 1 ] && grep -q 'Docker-Daemon ist nicht erreichbar' "${OUT}" && [ ! -e "${RESULT}" ] \
  && pass "Nicht erreichbarer Daemon: Abbruch vor dem Stack-Setup" \
  || fail "Setup läuft ohne Docker-Daemon weiter"

DAEMON_INVALID="${WORK}/daemon-invalid.json"
printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
FAKE_ROUTES='[{"dst":"10.0.0.0/8","dev":"ens18","scope":"link","prefsrc":"10.16.1.13"}]' \
  run_pool "${DAEMON_INVALID}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'überlappt 10.0.0.0/8 (ens18)' "${OUT}" \
  && pass "Pool in On-Link-Route wird abgewiesen" \
  || fail "Pool in On-Link-Route wurde akzeptiert"
[ "$(cat "${DAEMON_INVALID}")" = "${LOGS}" ] \
  && pass "abgewiesener Pool lässt daemon.json unverändert" || fail "daemon.json wurde trotz Fehler geschrieben"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
FAKE_ROUTES='[{"dst":"10.0.0.0/8","dev":"ens18","scope":"link","prefsrc":"10.16.1.13"}]' \
  run_pool "${DAEMON_INVALID}" 198.18.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "Pool außerhalb der On-Link-Route bleibt erlaubt" \
  || fail "freier Pool wurde abgewiesen: $(cat "${OUT}")"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
FAKE_ROUTES='[{"dst":"10.0.0.0/8","dev":"ens18","scope":"link","prefsrc":"10.16.1.13"},{"dst":"172.18.0.0/16","dev":"br-abc","scope":"link"}]' \
  run_pool "${DAEMON_INVALID}" 172.20.0.0/16 24 || RC=$?
[ "${RC}" -ne 0 ] && pass "Pool im Coder-Proxy-Vertrauensbereich wird abgewiesen" \
  || fail "172.20.0.0/16 wurde akzeptiert"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
FAKE_ROUTES='[{"dst":"10.0.0.0/8","dev":"ens18","scope":"link","prefsrc":"10.16.1.13"}]' \
  run_pool "${DAEMON_INVALID}" 172.0.0.0/8 24 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'Coder-Proxy' "${OUT}" \
  && pass "übergeordneter Pool mit Proxy-Vertrauensbereich wird abgewiesen" \
  || fail "übergeordneter Pool wurde akzeptiert"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
FAKE_ROUTES='[{"dst":"10.0.0.0/8","dev":"ens18","scope":"link","gateway":"10.0.0.1"}]' \
  run_pool "${DAEMON_INVALID}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "Route mit Gateway blockiert den Pool nicht" \
  || fail "Route mit Gateway wurde fälschlich als Sperre gewertet"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
FAKE_ROUTES='[{"dst":"10.201.0.0/24","dev":"docker0","scope":"link"}]' \
  run_pool "${DAEMON_INVALID}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "eigene Docker-Route blockiert den Pool nicht" \
  || fail "Docker-Route wurde fälschlich als Sperre gewertet"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 999.1.1.1/16 24 || RC=$?
[ "${RC}" -ne 0 ] && pass "Oktett > 255 wird abgewiesen" || fail "Oktett > 255 wurde akzeptiert"
grep -q 'kanonisches IPv4-CIDR' "${OUT}" && pass "CIDR-Fehler nennt Ursache" || fail "CIDR-Fehlermeldung fehlt"

printf '%s\n' "${LOGS}" > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 198.18.0.0/24 24 || RC=$?
[ "${RC}" -ne 0 ] && pass "zu kleiner Pool wird abgewiesen" || fail "zu kleiner Pool wurde akzeptiert"

MULTIPLE='{"default-address-pools":[{"base":"198.18.0.0/16","size":24},{"base":"198.19.0.0/16","size":24}]}'
printf '%s\n' "${MULTIPLE}" > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 198.18.0.0/16 24 || RC=$?
[ "${RC}" -ne 0 ] && [ "$(cat "${DAEMON_INVALID}")" = "${MULTIPLE}" ] \
  && pass "mehrere Pools werden abgewiesen und nicht umgeschrieben" \
  || fail "mehrere Pools akzeptiert oder umgeschrieben"

# Reale Netzabfrage und Startreihenfolge mit Docker-Stub. Bei der ersten
# Installation vergibt Docker das Subnetz erst beim Start von Postgres.
awk '/^compose_subnet\(\)/{f=1} f{print} f&&/^}$/{exit}' "$SETUP" > "$WORK/network.sh"
awk '/^COMPOSE_SUBNET=""/,/^write_compose$/' "$SETUP" >> "$WORK/network.sh"
awk '/^if \[ -z "\$COMPOSE_SUBNET" \]/,/^fi$/' "$SETUP" >> "$WORK/network.sh"
for scenario in fresh existing foreign; do
  if SCENARIO="$scenario" bash -euo pipefail -c '
    docker() {
      case "$1 $2" in
        "network ls") if [ "$SCENARIO" != fresh ]; then echo coder_default; fi ;;
        "network inspect")
          project=coder
          if [ "$SCENARIO" = foreign ]; then project=other; fi
          jq -n --arg p "$project" "[{Driver:\"bridge\",Labels:{\"com.docker.compose.project\":\$p,\"com.docker.compose.network\":\"default\"},IPAM:{Config:[{Subnet:\"198.18.5.0/24\"}]}}]" ;;
        "compose up") echo "$*" ;;
        *) exit 99 ;;
      esac
    }
    write_compose() { echo "render:$COMPOSE_SUBNET"; }
    source "$1"
  ' _ "$WORK/network.sh" > "$OUT" 2>&1; then
    case "$scenario:$(cat "$OUT")" in
      fresh:$'render:\ncompose up -d postgres\nrender:198.18.5.0/24'|existing:render:198.18.5.0/24)
        pass "$scenario: Coder vertraut nur dem ermittelten Compose-Netz und Loopback" ;;
      *) fail "$scenario: unerwartete Netz- oder Startfolge" ;;
    esac
  elif [ "$scenario" = foreign ] && grep -q 'kein eindeutiges IPv4-Netz' "$OUT"; then
    pass "fremdes coder_default wird nicht als Proxy-Quelle übernommen"
  else
    fail "$scenario: Ermittlung des Compose-Netzes fehlgeschlagen"
  fi
done

if [ "${FAIL}" -eq 0 ]; then
  echo "T-DOCKER-POOL: ALLE PRUEFUNGEN BESTANDEN"
fi
exit "${FAIL}"
