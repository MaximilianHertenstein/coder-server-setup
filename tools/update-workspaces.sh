#!/usr/bin/env bash
# update-workspaces.sh – setzt Workspaces eines Templates auf die aktive
# Template-Version, OHNE sie zu starten.
#
# Warum nicht `coder update`: Das startet den Workspace (laut Hilfe: "Will
# update and start a given workspace"). Bei 56 Workspaces würden damit alle
# gleichzeitig starten und Images ziehen. Dieses Skript erzeugt stattdessen
# einen Build mit Transition "stop": Terraform übernimmt die neue Version,
# der Workspace bleibt gestoppt.
#
# Aufruf:
#   ./tools/update-workspaces.sh --template sql            # nur anzeigen
#   ./tools/update-workspaces.sh --template sql --apply    # ausführen
#   ./tools/update-workspaces.sh --template sql --workspace muqadas --apply
#
# Standard ist der Trockenlauf. Ohne --apply ändert das Skript nichts.
set -euo pipefail
umask 077

TEMPLATE=""
WORKSPACE=""
APPLY=0
FROM_JSON=""
LIMIT=0

die() {
  printf 'Fehler: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Setzt Workspaces eines Templates auf die aktive Version, ohne sie zu starten.

Aufruf:
  update-workspaces.sh --template <name> [--workspace <name>] [--apply]
  update-workspaces.sh --from-json <verzeichnis> --template <name>

Optionen:
  --template <name>   Template, dessen Workspaces aktualisiert werden
  --workspace <name>  Nur diesen Workspace (für einen Probelauf)
  --apply             Wirklich Builds auslösen (Standard: Trockenlauf)
  --limit <n>         Höchstens n Workspaces bearbeiten
  --from-json <dir>   Kein Netzzugriff: liest workspaces.json und templates.json
  -h, --help          Diese Hilfe

Voraussetzungen: coder (eingeloggt) oder CODER_URL + CODER_SESSION_TOKEN,
curl, jq. Nur gestoppte Workspaces werden angefasst.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --template) TEMPLATE="${2:-}"; shift 2 ;;
    --workspace) WORKSPACE="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --limit) LIMIT="${2:-}"; shift 2 ;;
    --from-json) FROM_JSON="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unbekannte Option: $1 (--help)" ;;
  esac
done

[ -n "$TEMPLATE" ] || die "--template fehlt"
[[ "$LIMIT" =~ ^[0-9]+$ ]] || die "--limit erwartet eine Zahl"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ -n "$FROM_JSON" ]; then
  [ -r "$FROM_JSON/workspaces.json" ] || die "$FROM_JSON/workspaces.json fehlt"
  [ -r "$FROM_JSON/templates.json" ] || die "$FROM_JSON/templates.json fehlt"
  cp "$FROM_JSON/workspaces.json" "$WORK/workspaces.json"
  cp "$FROM_JSON/templates.json" "$WORK/templates.json"
  CODER_URL="${CODER_URL:-https://example.invalid}"
else
  command -v coder >/dev/null || die "coder nicht gefunden"
  command -v jq >/dev/null || die "jq nicht gefunden"
  command -v curl >/dev/null || die "curl nicht gefunden"

  if [ -z "${CODER_URL:-}" ]; then
    cfg="${CODER_CONFIG_DIR:-$HOME/.config/coderv2}"
    if [ -r "$cfg/url" ]; then
      CODER_URL="$(sed 's#^\(https\?://[^/]*\).*#\1#' "$cfg/url")"
    fi
  fi
  [ -n "${CODER_URL:-}" ] || die "CODER_URL ist nicht gesetzt"
  export CODER_URL

  coder list --all -o json > "$WORK/workspaces.json" \
    || die "coder list fehlgeschlagen (Login?)"
  coder templates list -o json > "$WORK/templates.json" \
    || die "coder templates list fehlgeschlagen (Login?)"
fi

ACTIVE="$(jq -r --arg n "$TEMPLATE" '.[] | select(.Template.name == $n) | .Template.active_version_id' "$WORK/templates.json")"
[ -n "$ACTIVE" ] || die "Template '$TEMPLATE' nicht gefunden"

# Auswahl: richtiges Template, optional ein Name, veraltet, gestoppt.
jq -r --arg n "$TEMPLATE" --arg a "$ACTIVE" --arg w "$WORKSPACE" '
  .[]
  | select(.template_name == $n)
  | select($w == "" or .name == $w)
  | select(.latest_build.template_version_id != $a)
  | [.name, .id, .latest_build.status, .latest_build.template_version_id[0:8], $a[0:8]]
  | @tsv
' "$WORK/workspaces.json" > "$WORK/outdated.tsv"

TOTAL=$(wc -l < "$WORK/outdated.tsv")
STOPPED=$(awk -F'\t' '$3 == "stopped"' "$WORK/outdated.tsv" | wc -l)
OTHER=$((TOTAL - STOPPED))

printf 'Template: %s\n' "$TEMPLATE"
printf 'Aktive Version: %s\n' "${ACTIVE:0:8}"
printf 'Veraltet: %d (davon gestoppt: %d, andere: %d)\n' "$TOTAL" "$STOPPED" "$OTHER"

if [ "$OTHER" -gt 0 ]; then
  printf 'Hinweis: %d Workspaces laufen oder starten gerade und werden übersprungen.\n' "$OTHER"
fi

if [ "$STOPPED" -eq 0 ]; then
  exit 0
fi

if [ "$APPLY" -eq 0 ]; then
  echo
  echo "Trockenlauf – es wird nichts geändert. Mit --apply ausführen:"
  awk -F'\t' '$3 == "stopped" {printf "  würde aktualisieren: %s (%s → %s)\n", $1, $4, $5}' "$WORK/outdated.tsv"
  exit 0
fi

# Token nur für den Schreibpfad.
TOKEN="${CODER_SESSION_TOKEN:-}"
if [ -z "$TOKEN" ]; then
  cfg="${CODER_CONFIG_DIR:-$HOME/.config/coderv2}"
  [ -r "$cfg/session" ] || die "kein Token (CODER_SESSION_TOKEN oder coder login)"
  TOKEN="$(cat "$cfg/session")"
fi
api() {
  curl -fsS --max-time 30 -H "Coder-Session-Token: ${TOKEN}" -H 'Content-Type: application/json' "$@"
}

COUNT=0
FAILED=0
while IFS=$'\t' read -r name id status oldv newv; do
  [ "$status" = "stopped" ] || continue
  if [ "$LIMIT" -gt 0 ] && [ "$COUNT" -ge "$LIMIT" ]; then
    echo "Limit von $LIMIT erreicht, Rest bleibt offen."
    break
  fi
  COUNT=$((COUNT + 1))
  printf 'aktualisiere %s (%s → %s) … ' "$name" "$oldv" "$newv"
  build="$(api -X POST -d "{\"transition\":\"stop\",\"template_version_id\":\"$ACTIVE\"}" \
    "${CODER_URL}/api/v2/workspaces/${id}/builds" | jq -r '.id // empty')"
  if [ -z "$build" ]; then
    echo "FEHLER (kein Build angelegt)"; FAILED=$((FAILED + 1)); continue
  fi
  bstatus=""
  for _ in $(seq 1 150); do
    bstatus="$(api "${CODER_URL}/api/v2/workspacebuilds/${build}" | jq -r '.job.status // empty')"
    case "$bstatus" in
      succeeded|failed|canceled) break ;;
    esac
    sleep 2
  done
  if [ "$bstatus" = "succeeded" ]; then
    echo "ok"
  else
    echo "FEHLER ($bstatus)"; FAILED=$((FAILED + 1))
  fi
done < "$WORK/outdated.tsv"

printf 'Fertig: %d aktualisiert, %d Fehler.\n' "$((COUNT - FAILED))" "$FAILED"
[ "$FAILED" -eq 0 ]
