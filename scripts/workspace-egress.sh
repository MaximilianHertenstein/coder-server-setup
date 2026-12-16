#!/bin/bash
# Workspace-Egress-Sperre für die DOCKER-USER-Kette (B3b, 2026-10-08):
# kompromittierte Workspace-Container sollen Schul-/Interne Netze (RFC1918)
# nicht erreichen. Offen bleibt alles andere: Internet-Ausgang, die Docker-
# eigenen Netze (Coder-Stack UND Workspace-Netze – darin laufen auch die
# Wege über publizierte Ports, die DOCKER-FORWARD bedient) und Rückverkehr.
#
# B3c (2026-11-24): Rückverkehr explizit freigeben. Die DROP-Regeln matchen
# nur das Ziel und trafen deshalb auch die Antworten publizierter Ports an
# Clients im Schulnetz (10/8) und an den IServ-Proxy (10.0.0.1): Port 80/443
# war aus dem Schulnetz nicht erreichbar, Ping und SSH schon. Die
# RETURN-Regel steht VOR den DROPs und lässt nur ESTABLISHED,RELATED durch;
# neue Verbindungen aus Containern nach 10/8 bleiben gesperrt.
#
# Aufruf: systemd-Unit coder-egress-firewall.service (nach docker.service,
# auch nach jedem Reboot) und jeder setup-coder.sh-Lauf (Schritt 4).
# Idempotent: -C prüft, -I setzt; die RETURN-Regel wird auf Position 1
# gehalten (eine neu eingefügte DROP-Regel würde sie sonst nach unten
# schieben). Ohne Docker legt -N die Kette an; Docker stellt seinen
# FORWARD-Sprung selbst wieder her und räumt den Inhalt nicht.
set -euo pipefail

iptables -N DOCKER-USER 2>/dev/null || true

for _net in 10.0.0.0/8 192.168.0.0/16; do
  if ! iptables -C DOCKER-USER -d "${_net}" -j DROP 2>/dev/null; then
    iptables -I DOCKER-USER 1 -d "${_net}" -j DROP
  fi
done

# Position prüfen, nicht nur Existenz: die erste Regel der Kette muss der
# RETURN für Rückverkehr sein. Sonst (Altbestand, manueller Eingriff) alle
# vorhandenen RETURN-Regeln entfernen und neu auf Position 1 setzen.
_first_rule="$(iptables -S DOCKER-USER | sed -n '2p')"
case "${_first_rule}" in
  *"-m conntrack --ctstate "*ESTABLISHED*"-j RETURN"*) ;;
  *)
    while iptables -D DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN 2>/dev/null; do :; done
    iptables -I DOCKER-USER 1 -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN
    ;;
esac

# OIDC (optional): Der coder-Container muss den Issuer für Discovery, JWKS
# und Token erreichen. Löst die Schul-DNS ihn intern nach RFC1918 auf, ist
# das eine NEW-Verbindung und würde von den DROP-Regeln verworfen. Deshalb
# eine Ausnahme nur für das Compose-Netz, nur zum konfigurierten Host und
# nur auf 443. Quelle: OIDC_INTERNAL_HOST in /opt/coder/oidc.env; leer oder
# ungültig = keine Ausnahme. Workspace-Netze bleiben gesperrt.
OIDC_ENV_FILE="${OIDC_ENV_FILE:-/opt/coder/oidc.env}"
# shellcheck source=scripts/lib/oidc-config.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/oidc-config.sh"
_oidc_internal_host=""
if ! oidc_load_config "$OIDC_ENV_FILE"; then
  echo "Keine OIDC-Ausnahme: $OIDC_ERROR" >&2
elif [ "$OIDC_ACTIVE" -eq 1 ]; then
  _oidc_internal_host=$OIDC_INTERNAL_HOST
fi

_compose_subnet=""
if command -v docker > /dev/null 2>&1; then
  _compose_subnet="$(docker network inspect coder_default \
    -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2> /dev/null | head -n1)"
fi

# Alte OIDC-Ausnahmen entfernen. Die aktuelle bleibt stehen; dadurch ist der
# zweite Lauf idempotent, ein Hostwechsel oder Abschalten räumt aber auf.
if [ -n "${_compose_subnet}" ]; then
  _rules="$(iptables -S DOCKER-USER)"
  while IFS= read -r _rule; do
    # iptables -S ergänzt auf Debian das implizite Match „-m tcp“.
    [[ "$_rule" =~ ^"-A DOCKER-USER -s ${_compose_subnet} -d "([0-9.]+)/32" -p tcp"(" -m tcp")?" --dport 443 -j RETURN"$ ]] || continue
    _host=${BASH_REMATCH[1]}
    [ "$_host" != "$_oidc_internal_host" ] || continue
    iptables -D DOCKER-USER -s "$_compose_subnet" -d "$_host/32" -p tcp --dport 443 -j RETURN
  done <<< "$_rules"
fi

if [ -n "${_oidc_internal_host}" ] && [ -n "${_compose_subnet}" ]; then
  if ! iptables -C DOCKER-USER -s "${_compose_subnet}" -d "${_oidc_internal_host}/32" \
    -p tcp --dport 443 -j RETURN 2> /dev/null; then
    iptables -I DOCKER-USER 2 -s "${_compose_subnet}" -d "${_oidc_internal_host}/32" \
      -p tcp --dport 443 -j RETURN
  fi
fi

# IPv6 bewusst aus: die Compose-Netze laufen mit EnableIPv6=false, Container
# haben damit keinen v6-Pfad ins Schulnetz.
exit 0
