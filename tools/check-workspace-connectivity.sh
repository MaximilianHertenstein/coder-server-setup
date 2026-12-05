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
skip() { echo "SKIP: $1"; }

DOMAIN=${DOMAIN_CODER:-coder.ghse-unterricht.de}
CODER_CONTAINER=${CODER_CONTAINER:-coder}
PYPI_TEST=${PYPI_TEST:-https://pypi.org/simple/}
MAVEN_TEST=${MAVEN_TEST:-https://repo.maven.apache.org/maven2/}
SOCAT=${SOCAT:-/usr/bin/socat}
PORT_CODER=${PORT_CODER:-15998}
PORT_PAKET=${PORT_PAKET:-15999}

WORK=$(mktemp -d)
pids=()
preflight_net=""
cleanup() {
  for pid in "${pids[@]:-}"; do kill "$pid" 2>/dev/null || true; done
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
if ss -ltnH 'sport = :3128' 2>/dev/null | grep -q '127\.0\.0\.1:3128' \
    && ! ss -ltnH 'sport = :3128' 2>/dev/null | grep -qE '0\.0\.0\.0:3128|\*:3128|\[::\]:3128'; then
  pass "Paket-Proxy lauscht nur auf 127.0.0.1:3128"
else
  fail "Paket-Proxy lauscht nicht ausschließlich auf 127.0.0.1:3128"
fi

# --- Docker-Adresspool -----------------------------------------------------
# Jeder laufende v3-Workspace bekommt ein eigenes /24. Ohne einen großen
# default-address-pools-Pool scheitert der Start nach wenigen Workspaces.
if ! command -v jq > /dev/null 2>&1; then
  fail "jq fehlt; Docker-Adresspool kann nicht geprüft werden"
elif jq -e '.["default-address-pools"] | type == "array" and length > 0' \
    /etc/docker/daemon.json > /dev/null 2>&1; then
  pass "Docker-Adresspool für Workspace-Netze ist konfiguriert"
else
  fail "Docker-Adresspool fehlt: /etc/docker/daemon.json braucht default-address-pools"
fi

preflight_net="coder-preflight-$$-${RANDOM}"
if docker network create "${preflight_net}" > /dev/null 2> "${WORK}/net.err"; then
  subnet=$(docker network inspect "${preflight_net}" \
    --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)
  if docker network rm "${preflight_net}" > /dev/null 2>&1; then
    preflight_net=""
  fi
  pass "Docker kann ein Workspace-Netz anlegen (${subnet:-Subnetz unbekannt})"
else
  fail "Docker kann kein Workspace-Netz anlegen: $(tr '\n' ' ' < "${WORK}/net.err")"
  preflight_net=""
fi

# --- KI-Gateway aus --------------------------------------------------------
if ! env_aus=$(docker exec "$CODER_CONTAINER" printenv CODER_AI_GATEWAY_ENABLED CODER_AI_GATEWAY_ALLOW_BYOK 2>&1); then
  fail "Coder-Container '${CODER_CONTAINER}' nicht lesbar: ${env_aus}"
elif [ "$(printf '%s\n' "$env_aus" | grep -cx 'false')" -eq 2 ]; then
  pass "KI-Gateway und BYOK sind im Coder-Container aus"
else
  fail "KI-Gateway oder BYOK ist nicht aus: ${env_aus:-keine Ausgabe}"
fi

# --- Relay-Proben über temporäre TCP-Brücken -------------------------------
if [ ! -x "$SOCAT" ]; then
  skip "socat fehlt; Relay-Proben übersprungen"
else
  "$SOCAT" "TCP4-LISTEN:${PORT_CODER},bind=127.0.0.1,reuseaddr,fork" \
    "UNIX-CONNECT:/run/coder-workspace-relay/coder.sock" > "$WORK/coder.log" 2>&1 &
  pids+=("$!")
  "$SOCAT" "TCP4-LISTEN:${PORT_PAKET},bind=127.0.0.1,reuseaddr,fork" \
    "UNIX-CONNECT:/run/coder-package-relay/proxy.sock" > "$WORK/paket.log" 2>&1 &
  pids+=("$!")
  sleep 1

  if [ "$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "https://$DOMAIN/healthz" 2>/dev/null)" = 200 ]; then
    pass "Coder /healthz erreichbar"
  else
    fail "Coder /healthz nicht erreichbar"
  fi

  # Eine Anfrage durch den Coder-Socket: TLS bis Caddy. Der Socket ist ein
  # transparenter TCP-Durchgang, kein HTTP-Proxy; daher --resolve statt -x.
  if curl -sS --max-time 10 --resolve "$DOMAIN:${PORT_CODER}:127.0.0.1" \
      -o /dev/null -w '%{http_code}' "https://$DOMAIN:${PORT_CODER}/healthz" 2>/dev/null | grep -qx 200; then
    pass "Coder-Relay liefert HTTPS 200"
  else
    fail "Coder-Relay liefert kein HTTPS 200"
  fi

  proxy="http://127.0.0.1:${PORT_PAKET}"
  if [ "$(curl -sS --max-time 20 -x "$proxy" -o /dev/null -w '%{http_code}' "$PYPI_TEST" 2>/dev/null)" = 200 ]; then
    pass "PyPI über den Paket-Proxy erreichbar"
  else
    fail "PyPI über den Paket-Proxy nicht erreichbar"
  fi
  if [ "$(curl -sS --max-time 20 -x "$proxy" -o /dev/null -w '%{http_code}' "$MAVEN_TEST" 2>/dev/null)" = 200 ]; then
    pass "Maven Central über den Paket-Proxy erreichbar"
  else
    fail "Maven Central über den Paket-Proxy nicht erreichbar"
  fi
  if [ "$(curl -sS --max-time 10 -x "$proxy" -o /dev/null -w '%{http_code}' http://example.com/ 2>/dev/null)" = 403 ]; then
    pass "Fremde Ziele werden abgewiesen (example.com → 403)"
  else
    fail "Fremde Ziele werden nicht abgewiesen"
  fi
  if curl -sS --max-time 10 -x "$proxy" https://api.openai.com/v1/models > "$WORK/ai.out" 2> "$WORK/ai.err"; then
    fail "api.openai.com ist über den Proxy erreichbar"
  elif grep -q 403 "$WORK/ai.err" "$WORK/ai.out"; then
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
