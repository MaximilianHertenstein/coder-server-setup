#!/bin/bash
# Vorabprüfung vor dem Template-Rollout, auf dem Coder-Host als root.
# Prüft beide Relay-Sockets, die Paket-Proxy-Allowlist und das
# abgeschaltete KI-Gateway. Verändert nichts dauerhaft und legt nichts
# dauerhaft an.
set -uo pipefail

# docker exec, die Socket-Rechte und der Adresspool brauchen root. Ohne diese
# Prüfung scheitert nur der KI-Gateway-Test und sieht wie ein echter Fehler aus.
if [ "$(id -u)" -ne 0 ]; then
  echo "FEHLER: Bitte als root ausführen: sudo env DOMAIN_CODER=... $0" >&2
  exit 1
fi

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

DOMAIN=${DOMAIN_CODER:-coder.ghse-unterricht.de}
CODER_CONTAINER=${CODER_CONTAINER:-coder}
PYPI_TEST=${PYPI_TEST:-https://pypi.org/simple/}
MAVEN_TEST=${MAVEN_TEST:-https://repo.maven.apache.org/maven2/}
SOCAT=${SOCAT:-/usr/bin/socat}
PORT_PAKET=${PORT_PAKET:-15999}

WORK=$(mktemp -d)
relay_pid=""
preflight_net=""
cleanup() {
  if [ -n "${relay_pid}" ]; then
    kill "${relay_pid}" 2>/dev/null || true
  fi
  if [ -n "${preflight_net}" ]; then
    docker network rm "${preflight_net}" > /dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# --- Sockets und Rechte ----------------------------------------------------
for paar in \
    "/run/coder-workspace-relay:coder.sock:Coder" \
    "/run/coder-package-relay:proxy.sock:Paket"; do
  dir=${paar%%:*}
  rest=${paar#*:}
  sock=${rest%%:*}
  name=${rest#*:}
  if [ -S "$dir/$sock" ] \
      && [ "$(stat -c '%a:%u:%g' "$dir" 2>/dev/null)" = "755:0:0" ] \
      && [ "$(stat -c '%a:%u:%g' "$dir/$sock" 2>/dev/null)" = "666:0:0" ]; then
    pass "${name}-Relay-Socket vorhanden (755:0:0 / 666:0:0)"
  else
    fail "${name}-Relay-Socket fehlt oder hat falsche Rechte: $dir/$sock"
  fi
done

# --- Squid nur lokal -------------------------------------------------------
if ss -ltnH 'sport = :3128' | awk '$4 == "127.0.0.1:3128" {local_seen=1}
    $4 != "127.0.0.1:3128" {other_seen=1} END {exit !(local_seen && !other_seen)}'; then
  pass "Paket-Proxy lauscht nur auf 127.0.0.1:3128"
else
  fail "Paket-Proxy lauscht nicht ausschließlich auf 127.0.0.1:3128"
fi

# --- Docker-Adresspool -----------------------------------------------------
# Jeder laufende Unterrichts-Workspace bekommt ein eigenes /24. Ohne einen großen
# default-address-pools-Pool scheitert der Start nach wenigen Workspaces.
pool_base="" pool_size=""
if ! command -v jq > /dev/null 2>&1; then
  fail "jq fehlt; Docker-Adresspool kann nicht geprüft werden"
elif pool=$(jq -er '.["default-address-pools"]
    | select(type == "array" and length == 1) | .[0]
    | select((.base | type == "string" and length > 0) and (.size | type == "number"))
    | [.base, .size] | @tsv' /etc/docker/daemon.json 2>/dev/null); then
  IFS=$'\t' read -r pool_base pool_size <<< "$pool"
  pass "Docker-Adresspool für Workspace-Netze ist konfiguriert (${pool_base})"
else
  fail "Docker-Adresspool fehlt oder ist ungültig: /etc/docker/daemon.json braucht genau einen default-address-pools-Eintrag"
fi

preflight_net="coder-preflight-$$-${RANDOM}"
if docker network create --internal "${preflight_net}" > /dev/null 2> "${WORK}/net.err"; then
  subnet=$(docker network inspect "${preflight_net}" \
    --format '{{(index .IPAM.Config 0).Subnet}}' 2>/dev/null || true)
  if docker network rm "${preflight_net}" > /dev/null 2>&1; then
    preflight_net=""
  else
    fail "Docker-Testnetz ${preflight_net} konnte nicht entfernt werden"
  fi
  if [ -z "${subnet}" ]; then
    fail "Docker-Testnetz hat kein lesbares Subnetz"
  elif [ -n "${pool_base}" ]; then
    pass "Docker kann ein Workspace-Netz anlegen (${subnet})"
    if python3 -c 'from ipaddress import IPv4Network
import sys
net, pool, size = sys.argv[1:]
subnet = IPv4Network(net)
sys.exit(not (subnet.subnet_of(IPv4Network(pool)) and subnet.prefixlen == int(size)))' \
        "${subnet}" "${pool_base}" "${pool_size}"; then
      pass "Workspace-Netz ${subnet} passt zum konfigurierten Pool ${pool_base} (/${pool_size})"
    else
      fail "Workspace-Netz ${subnet} passt nicht zum konfigurierten Pool ${pool_base} (/${pool_size}); Docker-Konfiguration und ausstehenden Neustart prüfen"
    fi
  fi
else
  fail "Docker kann kein Workspace-Netz anlegen: $(tr '\n' ' ' < "${WORK}/net.err")"
  preflight_net=""
fi

# --- Egress und Host-SSH ---------------------------------------------------
for _net in 10.0.0.0/8 192.168.0.0/16; do
  if iptables -C DOCKER-USER -d "${_net}" -j DROP 2>/dev/null; then
    pass "DOCKER-USER sperrt Container-Zugriff nach ${_net}"
  else
    fail "DOCKER-USER sperrt ${_net} nicht – coder-egress-firewall prüfen"
  fi
done

if ! command -v sshd > /dev/null 2>&1; then
  fail "sshd fehlt; SSH-Ports für die Workspace-Sperre nicht prüfbar"
elif ! sshd -T > /dev/null 2>&1; then
  fail "sshd -T fehlgeschlagen; SSH-Ports nicht prüfbar"
elif [ -n "${pool_base}" ]; then
  pool_re=$(printf '%s' "${pool_base}" | sed 's/\./\\./g')
  for _p in $(sshd -T 2>/dev/null | awk '/^port /{print $2}' | sort -u); do
    if ufw status 2>/dev/null | grep -qE "^${_p}/tcp[[:space:]]+DENY[[:space:]]+${pool_re}([[:space:]]|$)"; then
      pass "SSH-Port ${_p}/tcp ist für den Workspace-Pool ${pool_base} gesperrt"
    else
      fail "SSH-Port ${_p}/tcp ist für den Workspace-Pool ${pool_base} NICHT gesperrt"
    fi
  done
fi

# --- KI-Gateway aus --------------------------------------------------------
if ! env_aus=$(docker exec "$CODER_CONTAINER" printenv CODER_AI_GATEWAY_ENABLED CODER_AI_GATEWAY_ALLOW_BYOK 2>&1); then
  fail "Coder-Container '${CODER_CONTAINER}' nicht lesbar: ${env_aus}"
elif [ "$(printf '%s\n' "$env_aus" | grep -cx 'false')" -eq 2 ]; then
  pass "KI-Gateway und BYOK sind im Coder-Container aus"
else
  fail "KI-Gateway oder BYOK ist nicht aus: ${env_aus:-keine Ausgabe}"
fi

# --- Relay-Proben ----------------------------------------------------------
if [ "$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "https://$DOMAIN/healthz" 2>/dev/null)" = 200 ]; then
  pass "Coder /healthz erreichbar"
else
  fail "Coder /healthz nicht erreichbar"
fi

if curl -sS --max-time 10 --noproxy '*' --unix-socket /run/coder-workspace-relay/coder.sock \
    -o /dev/null -w '%{http_code}' "https://$DOMAIN/healthz" 2>/dev/null | grep -qx 200; then
  pass "Coder-Relay liefert HTTPS 200"
else
  fail "Coder-Relay liefert kein HTTPS 200"
fi

if [ ! -x "$SOCAT" ]; then
  fail "socat fehlt; Paket-Relay nicht prüfbar"
else
  "$SOCAT" "TCP4-LISTEN:${PORT_PAKET},bind=127.0.0.1,reuseaddr,fork" \
    "UNIX-CONNECT:/run/coder-package-relay/proxy.sock" > "$WORK/paket.log" 2>&1 &
  relay_pid=$!
  sleep 1
  if ! kill -0 "${relay_pid}" 2>/dev/null; then
    fail "Paket-Relay-Test konnte Port ${PORT_PAKET} nicht öffnen: $(cat "$WORK/paket.log")"
    exit 1
  fi

  proxy="http://127.0.0.1:${PORT_PAKET}"
  if [ "$(curl -sS --max-time 20 --noproxy '' -x "$proxy" -o /dev/null -w '%{http_code}' "$PYPI_TEST" 2>/dev/null)" = 200 ]; then
    pass "PyPI über den Paket-Proxy erreichbar"
  else
    fail "PyPI über den Paket-Proxy nicht erreichbar"
  fi
  if [ "$(curl -sS --max-time 20 --noproxy '' -x "$proxy" -o /dev/null -w '%{http_code}' "$MAVEN_TEST" 2>/dev/null)" = 200 ]; then
    pass "Maven Central über den Paket-Proxy erreichbar"
  else
    fail "Maven Central über den Paket-Proxy nicht erreichbar"
  fi
  if [ "$(curl -sS --max-time 10 --noproxy '' -x "$proxy" -o /dev/null -w '%{http_code}' http://example.com/ 2>/dev/null)" = 403 ]; then
    pass "Fremde Ziele werden abgewiesen (example.com → 403)"
  else
    fail "Fremde Ziele werden nicht abgewiesen"
  fi
  if [ "$(curl -sS --max-time 10 --noproxy '' -x "$proxy" -o /dev/null -w '%{http_connect}' https://api.openai.com/v1/models 2>/dev/null)" = 403 ]; then
    pass "KI-Dienste werden abgewiesen (api.openai.com → 403)"
  else
    fail "api.openai.com: unerwartete Antwort"
  fi
fi

echo
if [ "$FAIL" -eq 0 ]; then
  echo "VORABPRUEFUNG: ALLES BESTANDEN"
else
  echo "VORABPRUEFUNG: FEHLER – Templates noch nicht aktivieren"
fi
exit "$FAIL"
