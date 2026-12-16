#!/bin/bash
# Paket-Proxy: Allowlist, lokaler Listener, Socket-Relay und Gegenprobe.
# Läuft ohne Server; die Squid-Konfigurationsprüfung wird übersprungen,
# wenn `squid` lokal fehlt.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }
skip() { echo "SKIP: $1"; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

CONF="${WORK}/coder-package-proxy.conf"
awk '/^write_managed "\/etc\/coder-package-proxy.conf"/{copy=1; next}
     copy && /^EOF$/{exit}
     copy{print}' "${SETUP}" > "${CONF}"

# --- Konfiguration ----------------------------------------------------------
[ -s "${CONF}" ] && pass "Squid-Konfiguration ist im Setup eingebettet" \
  || fail "Squid-Konfiguration fehlt im Setup"

grep -qx 'http_port 127.0.0.1:3128' "${CONF}" \
  && pass "Squid lauscht nur auf 127.0.0.1:3128" \
  || fail "Squid lauscht nicht ausschließlich auf 127.0.0.1:3128"

for ziel in pypi.org files.pythonhosted.org repo.maven.apache.org repo1.maven.org; do
  grep -F 'acl erlaubte_ziele dstdomain -n ' "${CONF}" | grep -Fwq "$ziel" \
    && pass "Allowlist enthält ${ziel}" \
    || fail "Allowlist enthält ${ziel} nicht"
done

grep -q '^http_access deny all$' "${CONF}" \
  && pass "Standard ist deny all" || fail "http_access deny all fehlt"
[ "$(grep -c '^http_access allow ' "${CONF}" || true)" -eq 1 ] \
  && grep -qx 'acl SSL_ports port 443' "${CONF}" \
  && grep -qx 'http_access allow CONNECT SSL_ports erlaubte_ziele' "${CONF}" \
  && pass "CONNECT nur auf 443 und erlaubte Ziele" \
  || fail "CONNECT-Regel fehlt oder ist zu weit"
grep -q '^cache deny all$' "${CONF}" \
  && pass "Kein Plattencache für CONNECT-Tunnel" || fail "cache deny all fehlt"

# --- Einheiten --------------------------------------------------------------
grep -q 'systemctl mask squid' "${SETUP}" \
  && pass "Distributionseinheit squid wird stillgelegt" \
  || fail "Distributionseinheit squid wird nicht stillgelegt"
grep -q 'ExecStart=/usr/sbin/squid -N -f /etc/coder-package-proxy.conf' "${SETUP}" \
  && pass "Eigener Squid-Dienst nutzt die verwaltete Konfiguration" \
  || fail "Eigener Squid-Dienst fehlt"
grep -q 'ListenStream=/run/coder-package-relay/proxy.sock' "${SETUP}" \
  && pass "Socket-Relay liegt unter /run/coder-package-relay" \
  || fail "Socket-Relay fehlt"
grep -q 'IPAddressAllow=127.0.0.1/32' "${SETUP}" \
  && pass "Relay darf nur 127.0.0.1 erreichen" \
  || fail "Relay-Adressbegrenzung fehlt"
grep -q "example.com → 403" "${SETUP}" \
  && pass "Setup prüft die Ablehnung fremder Ziele" \
  || fail "Gegenprobe gegen fremde Ziele fehlt"

# --- Squid-Parser, falls vorhanden -----------------------------------------
if command -v squid > /dev/null 2>&1; then
  if squid -k parse -f "${CONF}" > "${WORK}/squid-parse.log" 2>&1; then
    pass "squid -k parse akzeptiert die Konfiguration"
  else
    fail "squid -k parse lehnt die Konfiguration ab: $(tail -n 1 "${WORK}/squid-parse.log")"
  fi
else
  skip "squid fehlt lokal; Parserprüfung übersprungen"
fi

if [ "${FAIL}" -eq 0 ]; then
  echo "PASS: Paket-Proxy-Prüfungen bestanden"
else
  echo "FAIL: Paket-Proxy-Prüfungen fehlgeschlagen"
fi
exit "${FAIL}"
