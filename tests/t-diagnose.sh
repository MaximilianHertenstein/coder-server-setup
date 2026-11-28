#!/bin/bash
# diagnose.sh: Anonymisierung und Ausgabe. Läuft ohne Server und ohne
# Netzzugriff über --from-json.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOL="${REPO_ROOT}/tools/diagnose.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

mkdir -p "${WORK}/fixture"

cat > "${WORK}/fixture/workspaces.json" <<'EOF'
[
  {
    "id": "3e730f0e-5d11-4eac-8005-8d2b45c580e9",
    "name": "muqadas",
    "owner_name": "elnazalizada",
    "owner_id": "aaaa1111-2222-3333-4444-555555555555",
    "template_name": "sql",
    "latest_build": {
      "id": "57affb95-15d1-4c47-9c32-e9f35cd91247",
      "status": "failed",
      "transition": "start",
      "created_at": "2026-11-27T13:06:26.558494Z",
      "job": {
        "error": "pull access denied for sha256 for workspace muqadas, owner elnazalizada (elnazalizada@ghse.de) in /home/elnazalizada"
      }
    }
  },
  {
    "id": "765e49b0-2d0a-4e8a-b3cc-d120e1da80c4",
    "name": "sqlRomeo",
    "owner_name": "romeohaxhija",
    "owner_id": "bbbb1111-2222-3333-4444-555555555555",
    "template_name": "sql",
    "latest_build": {
      "id": "6dc9c51e-167a-4ce0-8602-39745be9ad14",
      "status": "stopped",
      "transition": "stop",
      "created_at": "2026-11-27T14:00:00Z",
      "job": {"error": null}
    }
  }
]
EOF

cat > "${WORK}/fixture/jobs.json" <<'EOF'
[
  {
    "id": "57affb95-0000-1111-2222-333333333333",
    "created_at": "2026-11-27T13:06:26.558494Z",
    "started_at": "2026-11-27T13:06:28Z",
    "completed_at": "2026-11-27T13:07:31Z",
    "status": "failed",
    "type": "workspace_build",
    "error": "terraform apply: exit status 1 for muqadas, contact elnazalizada@ghse.de, see /home/elnazalizada/startup.log",
    "metadata": {
      "template_name": "sql",
      "workspace_id": "3e730f0e-5d11-4eac-8005-8d2b45c580e9",
      "workspace_name": "muqadas",
      "workspace_build_transition": "start"
    }
  },
  {
    "id": "aaaa0000-1111-2222-3333-444444444444",
    "created_at": "2026-11-27T14:10:00Z",
    "started_at": null,
    "completed_at": null,
    "status": "pending",
    "type": "workspace_build",
    "error": null,
    "metadata": {
      "template_name": "sql",
      "workspace_id": "765e49b0-2d0a-4e8a-b3cc-d120e1da80c4",
      "workspace_name": "sqlRomeo",
      "workspace_build_transition": "start"
    }
  }
]
EOF

OUT="${WORK}/out.txt"
if bash "${TOOL}" --from-json "${WORK}/fixture" --since 30d > "${OUT}" 2>"${WORK}/err.txt"; then
  pass "diagnose.sh läuft mit --from-json durch"
else
  fail "diagnose.sh bricht ab: $(head -3 "${WORK}/err.txt")"
fi

# --- Keine personenbezogenen Daten ----------------------------------------
if grep -qiE 'muqadas|sqlRomeo|elnazalizada|romeohaxhija' "${OUT}"; then
  fail "Ausgabe enthält Workspace- oder Besitzernamen"
else
  pass "Ausgabe enthält keine Workspace- oder Besitzernamen"
fi

if grep -q '@ghse\.de' "${OUT}"; then
  fail "Ausgabe enthält eine E-Mail-Adresse"
else
  pass "Ausgabe enthält keine E-Mail-Adresse"
fi

if grep -q '/home/elnazalizada' "${OUT}"; then
  fail "Ausgabe enthält einen Home-Pfad mit Namen"
else
  pass "Ausgabe enthält keinen Home-Pfad mit Namen"
fi

# --- IDs und Ersatzmarker -------------------------------------------------
grep -q 'ws-3e730f0e' "${OUT}" \
  && pass "Workspace-Name ist durch die Workspace-ID ersetzt" \
  || fail "Workspace-ID fehlt in der Ausgabe"

grep -q 'user-aaaa1111' "${OUT}" \
  && pass "Besitzername ist durch die Besitzer-ID ersetzt" \
  || fail "Besitzer-ID fehlt in der Ausgabe"

grep -q '<email>' "${OUT}" \
  && pass "E-Mail-Adresse ist durch <email> ersetzt" \
  || fail "<email>-Marker fehlt"

grep -q '/home/<user>' "${OUT}" \
  && pass "Home-Pfad ist durch <user> ersetzt" \
  || fail "<user>-Marker fehlt"

# --- Technische Substanz bleibt -------------------------------------------
grep -q 'pull access denied for sha256' "${OUT}" \
  && pass "Fehlertext bleibt lesbar" \
  || fail "Fehlertext fehlt"

grep -q 'failed: 1' "${OUT}" \
  && pass "Statuszählung ist enthalten" \
  || fail "Statuszählung fehlt"

grep -q 'pending: 1' "${OUT}" \
  && pass "Provisioner-Warteschlange ist enthalten" \
  || fail "Provisioner-Warteschlange fehlt"

grep -q 'workspace_build' "${OUT}" \
  && pass "Job-Typ wird ausgegeben" \
  || fail "Job-Typ fehlt"

grep -q '63s' "${OUT}" \
  && pass "Dauer wird aus start/complete berechnet" \
  || fail "Dauer fehlt"

# --- Fehlerfälle ----------------------------------------------------------
if bash "${TOOL}" --since 30 > /dev/null 2>&1; then
  fail "ungültiges --since wird akzeptiert"
else
  pass "ungültiges --since wird abgelehnt"
fi

if bash "${TOOL}" --from-json "${WORK}/leer" > /dev/null 2>&1; then
  fail "fehlendes Fixture wird akzeptiert"
else
  pass "fehlendes Fixture wird abgelehnt"
fi

if bash "${TOOL}" --help | grep -q 'anonymisiert'; then
  pass "--help beschreibt die Anonymisierung"
else
  fail "--help fehlt oder beschreibt die Anonymisierung nicht"
fi

exit "${FAIL}"
