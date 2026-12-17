#!/bin/bash
# T-062 / B2-004 (Stand: allow statt limit, weil
# ufw limit die geteilte Schul-NAT drosselt; fail2ban bleibt der
# Brute-Force-Schutz, Netzgrenze am Router, D-SSH).
# Geprueft: die echten Stuecke aus setup-coder.sh (nach Zeilen extrahiert,
# mit Fake-ufw in /tmp, ohne Root, ohne Produktion):
#   Gate: ohne lesbaren ufw-Status = harter Abbruch; inaktiv = Warnung,
#         Lauf faehrt fort
#   Regelanwendung: Policy erst, dann allow fuer die erkannten sshd-Ports
#         (Schleife ueber SSHD_PORTS, idempotent), DAVOR die B3a-DENY-Regel
#         fuer Docker-Container-Netze (172.16.0.0/12, insert 1 = erste
#         Regel gewinnt), DANACH eigene alte limit-Regel loeschen (kein
#         Fenster ohne SSH-Regel); fremde/Operator-Regeln nie loeschen,
#         einzige Quellregel-Ausnahme ist die explizite 3001-Altbestands-Allowlist)
#   Abschlusscheck: jede erkannte Portnummer muss als ALLOW (Anywhere)
#         stehen; LIMIT oder fehlende Regel = Fehler; dazu die B3a-DENY-
#         Gegenregel als eigener Check (fehlt sie = Fehler)
#   Statisch: kein Bypass, kein Restore, kein Delete ausser eigene limit +
#         3001-Altbestand, keine Detektor-/Beschraenkungs-Zweiglogik,
#         keine "ufw limit"-Zeile
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SETUP="${REPO_ROOT}/setup-coder.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
BIN="${WORK}/bin"
mkdir -p "${BIN}"

# --- Extraktion der echten Fragmente aus setup-coder.sh ---------------------
RE_INACTIVE="$(sed -n "s/.*grep -qi '\(Status[^']*\)'.*/\1/p" "${SETUP}" | head -n1)"
[ -n "${RE_INACTIVE}" ] && pass "Inaktiv-Muster aus Quelle gelesen" || fail "Inaktiv-Muster fehlt"

GATE_ANCHOR='if ! UFW_OUT="$(ufw status numbered 2>/dev/null)"; then'
GATE_END='# Regelanwendung: einfache feste Folge.'
APPLY_START='# Regelanwendung: einfache feste Folge.'
APPLY_END='# Nur die Nicht-Defaults setzen.'
CHECK_START='UFW_STATUS="$(ufw status)"'
CHECK_END='# B13: ein einziger Check'

extract() {  # $1=Startanker $2=Endeanker $3=Ausgabedatei
  local s e hc ec
  hc="$(grep -cF "$1" "${SETUP}" || true)"
  ec="$(grep -cF "$2" "${SETUP}" || true)"
  s="$(grep -nF "$1" "${SETUP}" | cut -d: -f1 || true)"
  e="$(grep -nF "$2" "${SETUP}" | cut -d: -f1 || true)"
  if [ "${hc}" -eq 1 ] && [ "${ec}" -eq 1 ] && [ -n "${s}" ] && [ -n "${e}" ] && [ "${s}" -lt "${e}" ]; then
    awk -v a="${s}" -v b="${e}" 'NR>=a && NR<b {print}' "${SETUP}" > "$3"
    pass "Anker eindeutig ($(basename "$3"): Z.${s}-Z.${e})"
    return 0
  fi
  fail "Anker nicht eindeutig/ungeordnet fuer $(basename "$3"): Start=${hc}/${s} Ende=${ec}/${e}"
  return 1
}

extract "${GATE_ANCHOR}" "${GATE_END}" "${WORK}/gate.sh" || true
extract "${APPLY_START}" "${APPLY_END}" "${WORK}/apply.sh" || true
extract "${CHECK_START}" "${CHECK_END}" "${WORK}/check.sh" || true
awk '/^for port in 80\/tcp /,/^done$/' "$SETUP" > "$WORK/web.sh"
if (
  ok() { echo "ok $1"; }
  fail() { echo "fail $1"; }
  export UFW_STATUS=$'80/tcp DENY Anywhere\n443/tcp ALLOW Anywhere\n443/udp ALLOW 192.0.2.1'
  awk '/^ufw_has\(\)/,/^}/' "$SETUP" > "$WORK/has.sh"
  # shellcheck disable=SC1091
  source "$WORK/has.sh"
  # shellcheck disable=SC1091
  source "$WORK/web.sh"
) > "$WORK/web.out" && grep -q '^ok .*443/tcp' "$WORK/web.out" &&
  grep -q '^fail .*80/tcp' "$WORK/web.out" && grep -q '^fail .*443/udp' "$WORK/web.out"; then
  pass "Webports: DENY und einzelne Quellfreigaben zählen nicht als ALLOW Anywhere"
else
  fail "Webport-Freigaben falsch geprüft"
fi

for f in gate apply check; do
  bash -n "${WORK}/${f}.sh" && pass "extrahiertes ${f} ist syntaktisch gueltig" || fail "${f}-Syntax"
done

# --- Fake-ufw ---------------------------------------------------------------
# Der Zustand liegt in einer Datei: "delete"/"limit"/"allow"/"enable"
# schreiben FAKE_UFW_STATUS_AFTER, "status" liest den aktuellen Stand. Damit
# ist testbar, was passiert, ohne echtes ufw. Jeder Aufruf wird protokolliert
# (FAKE_UFW_CALLS).
cat > "${BIN}/ufw" <<'FAKE'
#!/usr/bin/env bash
rc="${FAKE_UFW_RC:-0}"
if [ "${rc}" -ne 0 ]; then
  echo "ERROR: fake ufw ${*} failed" >&2
  exit "${rc}"
fi
if [ -n "${FAKE_UFW_CALLS:-}" ]; then
  printf '%s\n' "${*}" >> "${FAKE_UFW_CALLS}"
fi
case " $* " in
  *" status "*)
    if [ -n "${FAKE_UFW_STATE:-}" ] && [ -f "${FAKE_UFW_STATE}" ]; then
      cat "${FAKE_UFW_STATE}"
    else
      printf '%s\n' "${FAKE_UFW_STATUS:-Status: inactive}"
    fi
    ;;
  *" default "*)
    # "ufw default allow outgoing" ist keine Regel und darf den Status
    # nicht auf den Nach-Zustand heben.
    printf 'Default changed\n'
    ;;
  *" delete "*|*" limit "*|*" allow "*|*" enable "*|*" insert "*)
    if [ -n "${FAKE_UFW_STATE:-}" ]; then
      printf '%s\n' "${FAKE_UFW_STATUS_AFTER:-${FAKE_UFW_STATUS:-Status: inactive}}" > "${FAKE_UFW_STATE}"
    fi
    printf 'Rule added to rule set\n'
    ;;
  *)
    printf 'Rule added to rule set\n'
    ;;
esac
FAKE
chmod +x "${BIN}/ufw"

export PATH="${BIN}:${PATH}"
export FAKE_UFW_CALLS="${WORK}/ufw.calls"
export FAKE_UFW_STATE="${WORK}/ufw.state"

# --- Helfer: Gate + Regelanwendung + Abschlusscheck im Subshell laufen ------
run_all() {  # $1=Status $2=Status nach Aenderung $3=RC $4=Markerdatei
  if [ "$#" -ne 4 ]; then
    echo "run_all: 4 Argumente erwartet, bekommen: $#" >&2
    return 2
  fi
  local status="$1" after="$2" rc="$3" marker="$4"
  (
    set -euo pipefail
    warn() { echo "WARN: $1"; }
    ok()   { echo "OK: $1"; }
    fail() { echo "FEHLER: $1"; }
    export SSHD_PORTS="${SSHD_PORTS:-22}"
    export DOCKER_ADDRESS_POOL_BASE="${DOCKER_ADDRESS_POOL_BASE:-172.16.0.0/12}"
    export FAKE_UFW_STATUS="${status}"
    export FAKE_UFW_STATUS_AFTER="${after}"
    export FAKE_UFW_RC="${rc}"
    printf '%s\n' "${status}" > "${FAKE_UFW_STATE}"
    # shellcheck source=/dev/null
    . "${WORK}/gate.sh"
    . "${WORK}/apply.sh"
    . "${WORK}/check.sh"
    echo "CHECK_CONTINUE" > "${marker}" 2>/dev/null || true
    echo "CHECK_CONTINUE"
  )
}

capture() {  # run_all ins File, Exit-Code setzen, ufw-Protokoll zuruecksetzen
  local out="${WORK}/out.txt" mk="${WORK}/marker.txt"
  rm -f "${mk}" "${FAKE_UFW_CALLS}"
  RC=0
  run_all "$@" "${mk}" > "${out}" 2>&1 || RC=$?
  OUT="$(cat "${out}")"
}

calls() { [ -f "${FAKE_UFW_CALLS}" ] && cat "${FAKE_UFW_CALLS}" || true; }
assert_rc() { [ "${RC}" = "$1" ] && pass "$2" || fail "$2 (rc=${RC}, erwartet $1)"; }
assert_out() { printf '%s' "${OUT}" | grep -qF -- "$1" && pass "$2" || fail "$2 (fehlt: $1)"; }
assert_no_out() { printf '%s' "${OUT}" | grep -qF -- "$1" && fail "$2 (unerwartet: $1)" || pass "$2"; }
assert_calls() { calls | grep -qF -- "$1" && pass "$2" || fail "$2 (fehlt im ufw-Protokoll: $1)"; }
assert_no_calls() { calls | grep -qF -- "$1" && fail "$2 (unerwartet im ufw-Protokoll: $1)" || pass "$2"; }

S_ACTIVE='Status: active
To                         Action      From
--                         ------      ----
22/tcp                     LIMIT       Anywhere
22/tcp (v6)                LIMIT       Anywhere (v6)'
S_ALLOW_WORLD='Status: active
OpenSSH                    ALLOW       Anywhere'
S_ALLOW_22_WORLD='Status: active
22/tcp                     ALLOW       Anywhere'
S_RESTRICT_OLD='Status: active
To                         Action      From
--                         ------      ----
22                         ALLOW       192.168.1.0/24
22/tcp                     LIMIT       Anywhere'
S_RESTRICT_KEEP='Status: active
To                         Action      From
--                         ------      ----
22                         ALLOW       192.168.1.0/24'
S_ONLY_80='Status: active
80/tcp                     ALLOW       Anywhere
443/tcp                    ALLOW       Anywhere'
S_ONLY_80_ALLOW='Status: active
80/tcp                     ALLOW       Anywhere
443/tcp                    ALLOW       Anywhere
22/tcp                     ALLOW       Anywhere'
# B3a: Nach-Zustand NACH dem insert 1 (DENY-Regel steht als erste Zeile,
# Schreibweise wie echtes "ufw status" ohne Richtungsangabe).
S_ALLOW_22_WORLD_D='Status: active
22/tcp                     DENY        172.16.0.0/12
22/tcp                     ALLOW       Anywhere'
S_ACTIVE_D='Status: active
To                         Action      From
--                         ------      ----
22/tcp                     DENY        172.16.0.0/12
22/tcp                     LIMIT       Anywhere
22/tcp (v6)                LIMIT       Anywhere (v6)'
S_ONLY_80_D='Status: active
22/tcp                     DENY        172.16.0.0/12
80/tcp                     ALLOW       Anywhere
443/tcp                    ALLOW       Anywhere'
S_POOL_OK='Status: active
22/tcp                     DENY        172.16.0.0/12
22/tcp                     DENY        198.18.0.0/16
22/tcp                     ALLOW       Anywhere'
S_POOL_MISSING='Status: active
22/tcp                     DENY        172.16.0.0/12
22/tcp                     ALLOW       Anywhere'

# --- Pfad A: alte limit-Regel vorhanden -------------------------------------
# Die eigene limit-Regel frueherer Laeufe wird nach dem neuen allow entfernt
# (allow zuerst, also nie ein Augenblick ohne SSH-Regel). Quellregeln nie
# anfassen, fremde Regeln nie loeschen.
capture "${S_ACTIVE}" "${S_ACTIVE}" 0
assert_rc 0 "Pfad A (weltweit limit) laeuft weiter"
assert_out "CHECK_CONTINUE" "Pfad A: Lauf geht weiter"
assert_no_out "WARN:" "Pfad A: keine WARNung"
assert_calls "allow 22/tcp" "Pfad A: allow wird gesetzt"
assert_calls "delete limit 22/tcp" "Pfad A: eigene alte limit-Regel wird entfernt"
assert_no_calls "delete allow from" "Pfad A: keine Quellregel wird geloescht"

# Pfad A ohne SSH-Regel: allow ist idempotent, delete limit = No-Op.
capture "${S_ONLY_80}" "${S_ONLY_80_ALLOW}" 0
assert_rc 0 "Pfad A (nur 80/443) laeuft weiter"
assert_calls "allow 22/tcp" "Pfad A: fehlende SSH-Regel wird als allow gesetzt"
assert_no_calls "delete allow from" "Pfad A (nur 80/443): keine Quellregel geloescht"

# --- Pfad C: UFW inaktiv ----------------------------------------------------
capture "Status: inactive" "${S_ALLOW_22_WORLD}" 0
assert_rc 0 "Pfad C (inactive) laeuft weiter"
assert_out "WARN:" "Pfad C: Hinweis ausgegeben"
assert_no_calls "delete allow from" "Pfad C: keine Quellregel wird geloescht"
assert_no_calls "show added" "Pfad C: kein show added (keine Quellregel-Detektion)"

# Pfad C: ufw-Befehl fehlt (rc=127) -> harter Abbruch. Ohne lesbaren Status
# ist keine Regel-/Policy-Aenderung sicher (B6/A1).
capture "" "" 127
assert_rc 1 "Pfad C (ufw fehlt): Abbruch vor jeder Aenderung"
assert_out "ufw-Status nicht lesbar" "Pfad C (ufw fehlt): Klartext-Meldung"

# --- Pfad B: Quellregeln bleiben unberuehrt ---------------------------------
# B11/D-SSH: keine Beschaenkungs-Zweiglogik; die Quellregel wird nie
# geloescht, allow + delete-eigene-limit laufen idempotent daneben.
capture "${S_RESTRICT_OLD}" "${S_RESTRICT_KEEP}" 0
assert_rc 0 "Pfad B (Quellregel + alte limit) laeuft weiter"
assert_calls "allow 22/tcp" "Pfad B: allow wird gesetzt"
assert_calls "delete limit 22/tcp" "Pfad B: eigene limit-Regel wird entfernt"
assert_no_calls "delete allow from" "Pfad B: Quellregel wird nie geloescht"

# Quellregel allein (keine 22-Regel): idempotenter Lauf.
capture "${S_RESTRICT_KEEP}" "${S_RESTRICT_KEEP}" 0
assert_rc 0 "Pfad B (nur Quellregel) laeuft weiter"
assert_calls "allow 22/tcp" "Pfad B: allow wird auch neben der Quellregel gesetzt"

# --- Pfad D: fremde allow-Regeln bleiben unangetastet -----------------------
# Frueher wurden drei allow-Schreibweisen geloescht und limit gesetzt; jetzt
# wird nichts geloescht ausser der eigenen limit-Regel.
capture "${S_ALLOW_WORLD}" "${S_ALLOW_WORLD}" 0
assert_rc 0 "Pfad D (OpenSSH-allow) laeuft weiter"
assert_no_calls "delete allow OpenSSH" "Pfad D: fremde/vorgefundene allow wird NICHT geloescht"
assert_calls "allow 22/tcp" "Pfad D: eigene allow-Regel wird gesetzt"

capture "${S_ALLOW_22_WORLD}" "${S_ALLOW_22_WORLD}" 0
assert_rc 0 "Pfad D (22/tcp-allow) laeuft weiter"
assert_no_calls "delete allow 22/tcp" "Pfad D: vorhandene 22/tcp-allow bleibt (idempotentes Skipping)"
assert_calls "allow 22/tcp" "Pfad D: allow wird idempotent aufgerufen"

# --- B3a: DENY fuer Docker-Container-Netze, VOR dem allow -------------------
capture "${S_ALLOW_22_WORLD}" "${S_ALLOW_22_WORLD}" 0
assert_calls "insert 1 deny from 172.16.0.0/12 to any port 22 proto tcp" \
  "B3a: DENY-Regel fuer 172.16.0.0/12 wird gesetzt"
INS_N="$(grep -nF 'insert 1 deny' "${FAKE_UFW_CALLS}" | head -n1 | cut -d: -f1 || true)"
ALW_N="$(grep -nF 'allow 22/tcp' "${FAKE_UFW_CALLS}" | head -n1 | cut -d: -f1 || true)"
if [ -n "${INS_N}" ] && [ -n "${ALW_N}" ] && [ "${INS_N}" -lt "${ALW_N}" ]; then
  pass "B3a: DENY-Insert vor dem ALLOW (Protokoll-Zeile ${INS_N} < ${ALW_N})"
else
  fail "B3a: Reihenfolge falsch (insert=${INS_N:-kein} allow=${ALW_N:-kein})"
fi
# Vorhandene eigene DENY wird nicht dupliziert (Pruefung gegen ufw status).
capture "${S_ALLOW_22_WORLD_D}" "${S_ALLOW_22_WORLD_D}" 0
assert_no_calls "insert 1 deny" "B3a: vorhandene DENY-Regel wird nicht dupliziert"
# Statische Verankerung im Quelltext.
grep -qF 'ufw insert 1 deny from 172.16.0.0/12' "${SETUP}" \
  && pass "B3a: insert-Zeile steht im Setup" \
  || fail "B3a: insert-Zeile fehlt im Setup"

# --- Workspace-Pool: eigene DENY-Regel vor dem allow ------------------------
DOCKER_ADDRESS_POOL_BASE=198.18.0.0/16
capture "${S_POOL_OK}" "${S_POOL_OK}" 0
assert_rc 0 "Workspace-Pool: vorhandene DENY laeuft weiter"
assert_out "Workspace-Pool 198.18.0.0/16 steht als DENY" \
  "Workspace-Pool: Abschlusscheck bestaetigt die DENY-Regel"
assert_no_calls "insert 1 deny from 198.18.0.0/16" \
  "Workspace-Pool: vorhandene DENY wird nicht dupliziert"

capture "${S_POOL_MISSING}" "${S_POOL_OK}" 0
assert_rc 0 "Workspace-Pool: fehlende DENY wird ergaenzt"
assert_calls "insert 1 deny from 198.18.0.0/16 to any port 22 proto tcp" \
  "Workspace-Pool: DENY wird gesetzt"
assert_out "Workspace-Pool 198.18.0.0/16 steht als DENY" \
  "Workspace-Pool: Abschlusscheck nach dem Insert"
S_POOL_OLD="Status: active
22/tcp                     DENY        172.16.0.0/12
22/tcp                     DENY        10.201.0.0/16
22/tcp                     ALLOW       Anywhere"
DOCKER_ADDRESS_POOL_OLD=10.201.0.0/16 capture "${S_POOL_OLD}" "${S_POOL_OK}" 0
assert_no_calls "delete deny" "Workspace-Pool: alte DENY-Regeln bleiben beim Poolwechsel erhalten"
unset DOCKER_ADDRESS_POOL_BASE

# --- Abschlusscheck ---------------------------------------------------------
capture "${S_ALLOW_22_WORLD}" "${S_ALLOW_22_WORLD_D}" 0
assert_out "SSH-Port 22/tcp steht als ALLOW" "Abschlusscheck: weltweite ALLOW-Regel als ok"
assert_out "Docker-Netze 172.16.0.0/12 stehen als DENY" "Abschlusscheck: B3a-DENY wird bestaetigt"
assert_out "ufw ist aktiv" "Abschlusscheck: Aktivitaet bestaetigt"

# Fehlt die DENY-Regel im Check-Zustand, meldet der Abschlusscheck das.
capture "${S_ALLOW_22_WORLD}" "${S_ALLOW_22_WORLD}" 0
assert_out "SSH-DENY für Docker-Netze" "Abschlusscheck: fehlende DENY-Regel wird gemeldet"

# Alte limit-Regel allein zaehlt NICHT mehr als erfuellt (D-SSH).
capture "${S_ACTIVE}" "${S_ACTIVE_D}" 0
assert_out "SSH-ALLOW-Regel fehlt" "Abschlusscheck: LIMIT ohne ALLOW = Fehler"
printf '%s' "${OUT}" | grep -qF "CHECK_CONTINUE" \
  && pass "Abschlusscheck: Lauf bricht bei fehlender ALLOW-Regel ab" \
  || fail "Abschlusscheck: bricht nicht ab"

capture "${S_ONLY_80}" "${S_ONLY_80_D}" 0
assert_out "SSH-ALLOW-Regel fehlt" "Abschlusscheck: fehlende Regel = Fehler"

# --- Statisch: keine stille Oeffnung, alte Schwachstelle weg ----------------
grep -qF 'CODER_ALLOW_SSH_DOWNGRADE' "${SETUP}" \
  && fail "Bypass-Variable ist noch im Setup" || pass "kein Bypass mehr im Setup"
grep -qF 'UFW_RESTORE' "${SETUP}" \
  && fail "Restore-Logik ist noch im Setup" || pass "kein Restore mehr im Setup"
grep -qF 'coder-ssh-downgrade' "${SETUP}" \
  && fail "Before/After-Protokolle sind noch im Setup" || pass "keine Downgrade-Protokolle mehr"
grep -qF 'delete allow from' "${SETUP}" \
  && fail "Quellregel wird noch geloescht" || pass "kein Delete einer Quellregel"
grep -qF '10.16.0.0/12' "${SETUP}" \
  && fail "harte Schulnetz-IP steht noch im Setup" || pass "keine hart kodierte Schulnetz-IP"
grep -qF 'UFW_RESTRICTED' "${SETUP}" \
  && fail "Beschraenkungs-Zweiglogik (UFW_RESTRICTED) ist noch im Setup" \
  || pass "keine Beschraenkungs-Zweiglogik mehr"
grep -qF 'quellbeschränkte SSH-Regel bleibt unangetastet' "${SETUP}" \
  && fail "alte Beschraenkungs-Meldung ist noch im Setup" \
  || pass "alte Beschraenkungs-Meldung entfernt"
grep -qF 'ufw show added' "${SETUP}" \
  && fail "ufw show added wird noch abgefragt (Quellregel-Detektion)" \
  || pass "kein ufw show added (kein Quellregel-Detektor)"
grep -qF 'ufw limit 22/tcp' "${SETUP}" \
  && fail "harte 'ufw limit 22/tcp'-Zeile ist noch im Setup" \
  || pass "keine 'ufw limit 22/tcp'-Zeile (allow statt limit)"

# Delete-Zaehlung: genau ZWEI Zeilen gesamt, EINE im Anwendungsblock.
# (1) eigene alte limit-Regel (im Block), (2) Altbestands-Schleife fuer die veralteten
# Grafana-3001-Regeln ausserhalb des Blocks – die einzige erlaubte
# Quellregel-Ausnahme.
DEL_ALL="$(grep -cF 'ufw --force delete' "${SETUP}" || true)"
DEL_APPLY="$(grep -cF 'ufw --force delete' "${WORK}/apply.sh" || true)"
[ "${DEL_ALL}" -eq 2 ] && [ "${DEL_APPLY}" -eq 1 ] \
  && pass "2 Delete-Zeilen gesamt (limit + 3001-Altbestand), 1 im Anwendungsblock" \
  || fail "Delete-Zeilen: gesamt=${DEL_ALL} im Block=${DEL_APPLY} (erwartet 2/1)"
grep -qF 'ufw --force delete limit 22/tcp' "${SETUP}" \
  && pass "Delete trifft nur die eigene limit-Regel" \
  || fail "eigene limit-Regel wird nicht geloescht"

# 3001-Altbestand: genau eine Delete-Zeile ueber _spec, und die Allowlist
# enthaelt AUSSCHLIESSLICH 3001-Specs (kein Trojaner fuer andere Regeln).
DEL_SPEC="$(grep -cF 'ufw --force delete allow ${_spec}' "${SETUP}" || true)"
[ "${DEL_SPEC}" -eq 1 ] \
  && pass "genau eine 3001-Delete-Zeile ueber _spec" \
  || fail "3001-Delete-Zeilen ueber _spec: ${DEL_SPEC} (erwartet 1)"
LOOP_SPECS="$(awk '/^for _spec in/{f=1} f{print} f&&/ufw --force delete allow/{exit}' "${SETUP}")"
SPEC_TOTAL="$(printf '%s\n' "${LOOP_SPECS}" | grep -c '^  "' || true)"
SPEC_BAD="$(printf '%s\n' "${LOOP_SPECS}" | grep '^  "' | grep -vc '3001' || true)"
if [ "${SPEC_TOTAL}" -ge 1 ] && [ "${SPEC_BAD}" -eq 0 ]; then
  pass "Allowlist-Loop: ${SPEC_TOTAL} Spec(s), alle mit 3001"
else
  fail "Allowlist-Loop: total=${SPEC_TOTAL} ohne-3001=${SPEC_BAD} (nur 3001-Specs erlaubt)"
fi

# SSH-Regel kommt aus der erkannten Portliste, nicht aus einer Festzahl.
grep -qF 'ufw allow "${_ssh_p}/tcp"' "${SETUP}" \
  && pass "allow in der Schleife ueber SSHD_PORTS" \
  || fail "allow-Schleife ueber SSHD_PORTS fehlt"
grep -qF 'ufw_has "${_p}/tcp" ALLOW Anywhere' "${SETUP}" \
  && pass "Abschlusscheck filtert ALLOW-Zeilen der erkannten Ports" \
  || fail "ALLOW-Filter im Abschlusscheck fehlt"
LC="$(grep -nF 'UFW_OUT="$(ufw status numbered' "${SETUP}" | cut -d: -f1 || true)"
LI="$(grep -nF "grep -qi 'Status:" "${SETUP}" | cut -d: -f1 || true)"
LA="$(grep -nF '# Regelanwendung: einfache feste Folge.' "${SETUP}" | cut -d: -f1 || true)"
[ -n "${LC}" ] && [ -n "${LI}" ] && [ -n "${LA}" ] && [ "${LC}" -lt "${LI}" ] && [ "${LI}" -lt "${LA}" ] \
  && pass "Status-Gate VOR Inaktiv-Hinweis VOR Anwendung (Z.${LC} < Z.${LI} < Z.${LA})" \
  || fail "Reihenfolge falsch (${LC}/${LI}/${LA})"
NT="$(grep -cF '| tee "${UFW_' "${SETUP}" || true)"
[ "${NT}" -eq 0 ] && pass "keine Before/After-Protokolle per tee" || fail "tee-Anzahl=${NT} (erwartet 0)"

if [ "${FAIL}" -eq 0 ]; then
  echo "T-B2-004: ALLE PRUEFUNGEN BESTANDEN"
else
  echo "T-B2-004: FEHLGESCHLAGEN"
fi
exit "${FAIL}"
