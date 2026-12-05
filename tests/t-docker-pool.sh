#!/bin/bash
# Docker-Adresspool: Validierung und jq-Merge aus setup-coder.sh.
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

awk '/^# Adresspool validieren und ergänzen/{f=1}
     f && /^# GID der docker-Gruppe merken/{exit}
     f{print}' "${SETUP}" > "${BLOCK}"
[ -s "${BLOCK}" ] && pass "Pool-Block extrahiert" || fail "Pool-Block fehlt"
bash -n "${BLOCK}" && pass "Pool-Block syntaktisch gültig" || fail "Pool-Block-Syntax"

run_pool() {
  local daemon=$1 base=$2 size=$3
  rm -f "${RESULT}"
  (
    set -euo pipefail
    warn() { :; }
    export DAEMON_JSON="${daemon}"
    export DOCKER_ADDRESS_POOL_BASE="${base}"
    export DOCKER_ADDRESS_POOL_SIZE="${size}"
    # shellcheck disable=SC2034 # Vom extrahierten Block gelesen.
    daemon_config=$(cat "${daemon}")
    DOCKER_DAEMON_CHANGED=0
    dockerd() { return 0; }
    docker() {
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

DAEMON="${WORK}/daemon.json"
printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}' > "${DAEMON}"

RC=0
run_pool "${DAEMON}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "fehlender Pool: Lauf ok" || fail "fehlender Pool: rc=${RC} ($(cat "${OUT}"))"
[ "$(jq -r '.["default-address-pools"][0].base' "${DAEMON}")" = "10.201.0.0/16" ] \
  && pass "fehlender Pool wird ergänzt" || fail "Pool wurde nicht ergänzt"
[ "$(jq -r '.["default-address-pools"][0].size' "${DAEMON}")" = "24" ] \
  && pass "Pool-Größe 24 gesetzt" || fail "Pool-Größe falsch"
[ "$(cat "${RESULT}")" = "1" ] && grep -q 'nicht wie konfiguriert aktiv' "${OUT}" \
  && pass "Änderung meldet ausstehenden Docker-Neustart" \
  || fail "Änderungsmarker: $(cat "${RESULT}" 2>/dev/null || echo fehlt)"

RC=0
run_pool "${DAEMON}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "vorhandener Pool: Lauf ok" || fail "vorhandener Pool: rc=${RC} ($(cat "${OUT}"))"
[ "$(cat "${RESULT}")" = "0" ] \
  && pass "vorhandener Pool bleibt unverändert" || fail "vorhandener Pool wurde angefasst: $(cat "${RESULT}")"
grep -q 'nicht wie konfiguriert aktiv' "${OUT}" \
  && pass "ausstehender Neustart bleibt beim Wiederholungslauf sichtbar" || fail "falsches OK beim Wiederholungslauf"
ACTIVE_POOL='[{"Base":"10.201.0.0/16","Size":24}]' run_pool "${DAEMON}" 10.201.0.0/16 24
if grep -q 'nicht wie konfiguriert aktiv' "${OUT}"; then
  fail "aktiver Pool meldet ausstehenden Neustart"
else
  pass "aktiver Pool braucht keinen Neustart"
fi

DAEMON_OTHER="${WORK}/daemon-other.json"
printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"},"default-address-pools":[{"base":"10.202.0.0/16","size":24}]}' > "${DAEMON_OTHER}"
RC=0
run_pool "${DAEMON_OTHER}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -eq 0 ] && pass "vorhandener abweichender Pool: Lauf ok" \
  || fail "vorhandener abweichender Pool: rc=${RC} ($(cat "${OUT}"))"
[ "$(jq -r '.["default-address-pools"][0].base' "${DAEMON_OTHER}")" = "10.202.0.0/16" ] \
  && pass "vorhandener abweichender Pool hat Vorrang" \
  || fail "vorhandener abweichender Pool wurde überschrieben"

DAEMON_INVALID="${WORK}/daemon-invalid.json"
printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}' > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 999.1.1.1/16 24 || RC=$?
[ "${RC}" -ne 0 ] && pass "Oktett > 255 wird abgewiesen" || fail "Oktett > 255 wurde akzeptiert"
grep -q 'kanonisches IPv4-CIDR' "${OUT}" && pass "CIDR-Fehler nennt Ursache" || fail "CIDR-Fehlermeldung fehlt"

printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}' > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 10.201.0.0/24 24 || RC=$?
[ "${RC}" -ne 0 ] && pass "zu kleiner Pool wird abgewiesen" || fail "zu kleiner Pool wurde akzeptiert"

printf '%s\n' '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}' > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 172.20.0.0/16 24 || RC=$?
[ "${RC}" -ne 0 ] && pass "Pool im Coder-Proxy-Vertrauensbereich wird abgewiesen" \
  || fail "172.20.0.0/16 wurde akzeptiert"

RC=0
run_pool "${DAEMON_INVALID}" 172.0.0.0/8 24 || RC=$?
[ "${RC}" -ne 0 ] && grep -q 'überlappt den Coder-Proxy-Vertrauensbereich' "${OUT}" \
  && pass "übergeordneter Pool mit Proxy-Vertrauensbereich wird abgewiesen" \
  || fail "übergeordneter Pool wurde akzeptiert"

MULTIPLE='{"default-address-pools":[{"base":"10.201.0.0/16","size":24},{"base":"10.202.0.0/16","size":24}]}'
printf '%s\n' "${MULTIPLE}" > "${DAEMON_INVALID}"
RC=0
run_pool "${DAEMON_INVALID}" 10.201.0.0/16 24 || RC=$?
[ "${RC}" -ne 0 ] && [ "$(cat "${DAEMON_INVALID}")" = "${MULTIPLE}" ] \
  && pass "mehrere Pools werden abgewiesen und nicht umgeschrieben" \
  || fail "mehrere Pools akzeptiert oder umgeschrieben"

if [ "${FAIL}" -eq 0 ]; then
  echo "T-DOCKER-POOL: ALLE PRUEFUNGEN BESTANDEN"
fi
exit "${FAIL}"
