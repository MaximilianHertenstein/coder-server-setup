#!/usr/bin/env bash
# update-workspaces.sh – setzt Workspaces auf die jeweils aktive
# Template-Version, OHNE sie zu starten.
#
# Warum nicht `coder update`: Das startet den Workspace (laut Hilfe: "Will
# update and start a given workspace"). Bei 56 Workspaces würden damit alle
# gleichzeitig starten und Images ziehen. Dieses Skript erzeugt stattdessen
# einen Build mit Transition "stop": Terraform übernimmt die neue Version,
# der Workspace bleibt gestoppt.
#
# Aufruf:
#   ./tools/update-workspaces.sh --template sql,python     # nur anzeigen
#   ./tools/update-workspaces.sh --template sql --apply    # ausführen
#   ./tools/update-workspaces.sh --template sql --workspace <id> --apply
#
# Standard ist der Trockenlauf. Ohne --apply ändert das Skript nichts.
set -euo pipefail
umask 077

TEMPLATE=""
WORKSPACE=""
APPLY=0
FROM_JSON=""
LIMIT=0
TIMEOUT=600

die() {
  printf 'Fehler: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Setzt Workspaces auf die jeweils aktive Version, ohne sie zu starten.

Aufruf:
  update-workspaces.sh --template <name> [--workspace <name>] [--apply]
  update-workspaces.sh --from-json <verzeichnis> --template <name>

Optionen:
  --template <liste>  Ein oder mehrere Templates, z. B. sql,python
  --workspace <id/name> Nur bei einem Template; mehrdeutige Namen werden abgelehnt
  --apply             Wirklich Builds auslösen (Standard: Trockenlauf)
  --limit <n>         Insgesamt höchstens n Workspaces bearbeiten (0: alle)
  --timeout <sek>     Wartezeit je Build (Standard: 600, danach kein weiterer Build)
  --from-json <dir>   Kein Netzzugriff: liest workspaces.json und templates.json
  -h, --help          Diese Hilfe

Voraussetzungen: coder, curl, jq. CLI-Login oder CODER_URL + CODER_SESSION_TOKEN.
Nur gestoppte Workspaces werden angefasst.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --template|--workspace|--limit|--timeout|--from-json)
      [ $# -ge 2 ] && [ -n "$2" ] || die "Option $1 braucht einen Wert" ;;
  esac
  case "$1" in
    --template) TEMPLATE="${2:-}"; shift 2 ;;
    --workspace) WORKSPACE="${2:-}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --limit) LIMIT="${2:-}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-}"; shift 2 ;;
    --from-json) FROM_JSON="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unbekannte Option: $1 (--help)" ;;
  esac
done

[ -n "$TEMPLATE" ] || die "--template fehlt"
[[ -z $WORKSPACE || $TEMPLATE != *,* ]] || die "--workspace erfordert genau ein Template"
[[ "$LIMIT" =~ ^[0-9]+$ ]] && [ "$LIMIT" -ge 0 ] 2>/dev/null || die "--limit erwartet eine gültige Zahl"
[[ "$TIMEOUT" =~ ^[1-9][0-9]*$ ]] && [ "$TIMEOUT" -le 3600 ] || die "--timeout erwartet 1–3600 Sekunden"
command -v jq >/dev/null || die "jq nicht gefunden"
if [ -n "$FROM_JSON" ] && [ "$APPLY" -eq 1 ]; then
  die "--from-json ist offline; --apply ist dabei nicht erlaubt"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ -n "$FROM_JSON" ]; then
  [ -r "$FROM_JSON/workspaces.json" ] || die "$FROM_JSON/workspaces.json fehlt"
  [ -r "$FROM_JSON/templates.json" ] || die "$FROM_JSON/templates.json fehlt"
  cp "$FROM_JSON/workspaces.json" "$WORK/workspaces.json"
  cp "$FROM_JSON/templates.json" "$WORK/templates.json"
else
  command -v coder >/dev/null || die "coder nicht gefunden"
  command -v curl >/dev/null || die "curl nicht gefunden"

  # shellcheck source=tools/coder-login.inc.sh
  . "$(dirname "${BASH_SOURCE[0]}")/coder-login.inc.sh"
  load_coder_login

  coder list --all -o json > "$WORK/workspaces.json" \
    || die "coder list fehlgeschlagen (Login?)"
  coder templates list -o json > "$WORK/templates.json" \
    || die "coder templates list fehlgeschlagen (Login?)"
  if [ "$APPLY" -eq 1 ]; then use_curl_session; else unset CODER_SESSION_TOKEN; fi
fi

# Den ganzen Auftrag vor dem ersten Build prüfen, auch bei mehreren Templates.
jq -en --slurpfile ws "$WORK/workspaces.json" --slurpfile templates "$WORK/templates.json" \
  --arg names "$TEMPLATE" --arg w "$WORKSPACE" '
  def require(condition; message): if condition then . else error(message) end;
  require([$ws, $templates] | all(length == 1 and (.[0] | type) == "array");
          "Ungültige Workspace- oder Template-Liste") |
  ($names | split(",")) as $list |
  require(($list | length) == ($list | unique | length); "Doppeltes Template") |
  [$list[] as $name |
    [$templates[0][].Template | select(.name == $name)] as $t |
    require(($t | length) == 1 and ($t[0].active_version_id // "") != "";
            "Template \($name) oder aktive Version nicht eindeutig gefunden") |
    $t[0].active_version_id as $active |
    [$ws[0][] | select(.template_name == $name and ($w == "" or .name == $w or .id == $w))] as $all |
    require($w == "" or ($all | length) == 1; "--workspace nicht eindeutig; vollständige ID verwenden") |
    [$all[] | select(.latest_build.template_version_id != $active)] as $old |
    {name: $name, active: $active, outdated: ($old | length),
     failed: ([$all[] | select(.latest_build.status == "failed")] | length),
     stopped: [$old[] | select(.latest_build.status == "stopped") |
               [.name, .id, $name, (.latest_build.template_version_id[0:8] // "-"), $active]]}]
' > "$WORK/plan.json"

jq -r '.[] | (.stopped | length) as $n |
  "Template: \(.name)\nAktive Version: \(.active[0:8])",
  "Veraltet: \(.outdated) (davon gestoppt: \($n), andere: \(.outdated - $n))",
  (select(.outdated > $n) | "Hinweis: \(.outdated - $n) nicht gestoppte Workspaces werden übersprungen."),
  (select(.failed > 0) | "WARNUNG: Letzter Build fehlgeschlagen: \(.failed). Bitte ./tools/diagnose.sh prüfen.")
' "$WORK/plan.json"

# Limit vor der erneuten Statusprüfung anwenden: keine Nachrücker.
jq -r --arg limit "$LIMIT" '
  ($limit | tonumber) as $n | [.[].stopped[]] |
  (if $n > 0 then .[:$n] else . end)[] | @tsv
' "$WORK/plan.json" > "$WORK/selected.tsv"
[ -s "$WORK/selected.tsv" ] || exit 0

if [ "$APPLY" -eq 0 ]; then
  echo
  echo "Trockenlauf – es wird nichts geändert. Mit --apply ausführen:"
  awk -F'\t' '{printf "  würde aktualisieren: %s (%s: %s → %.8s)\n", $1, $3, $4, $5}' "$WORK/selected.tsv"
  exit 0
fi

COUNT=0
FAILED=0
SKIPPED=0
while IFS=$'\t' read -r name id template oldv ACTIVE; do
  # Die Liste kann inzwischen Minuten alt sein. Derselbe aktuelle Snapshot
  # enthält den Workspace-Status und die aktive Template-Version.
  if ! current=$(api "${CODER_URL}/api/v2/workspaces/${id}"); then
    die "Status von Workspace ${id} nicht prüfbar; kein weiterer Build ausgelöst"
  fi
  if ! active_now=$(jq -er '.template_active_version_id // empty' <<< "$current"); then
    die "aktive Template-Version nicht prüfbar; kein weiterer Build ausgelöst"
  fi
  [ "$active_now" = "$ACTIVE" ] \
    || die "aktive Template-Version inzwischen geändert; Vorschau neu ausführen, kein weiterer Build ausgelöst"
  if ! jq -e --arg active "$ACTIVE" '.latest_build.status == "stopped" and .latest_build.template_version_id != $active' <<< "$current" > /dev/null; then
    printf 'übersprungen: %s (Status/Version inzwischen geändert)\n' "$name"
    SKIPPED=$((SKIPPED + 1))
    continue
  fi
  COUNT=$((COUNT + 1))
  printf 'aktualisiere %s (%s: %s → %s) … ' "$name" "$template" "$oldv" "${ACTIVE:0:8}"
  if ! build="$(api -X POST -H 'Content-Type: application/json' -d "{\"transition\":\"stop\",\"template_version_id\":\"$ACTIVE\"}" \
    "${CODER_URL}/api/v2/workspaces/${id}/builds" | jq -er '.id // empty')"; then
    echo "Auftrag nicht bestätigt; für Workspace ${id} kann dennoch ein Build laufen. Keine weiteren Builds ausgelöst." >&2
    exit 75
  fi
  bstatus=""
  deadline=$((SECONDS + TIMEOUT))
  while true; do
    if ! bstatus="$(api "${CODER_URL}/api/v2/workspacebuilds/${build}" | jq -er '.job.status // empty')"; then
      echo "Status unbekannt; Build ${build} kann weiterlaufen. Keine weiteren Builds ausgelöst." >&2
      exit 75
    fi
    case "$bstatus" in
      succeeded|failed|canceled) break ;;
    esac
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "Zeitlimit: Build ${build} läuft weiter ($bstatus). Keine weiteren Builds ausgelöst." >&2
      exit 75
    fi
    sleep 2
  done
  if [ "$bstatus" = "succeeded" ]; then
    echo "ok"
  else
    echo "FEHLER ($bstatus)"; FAILED=$((FAILED + 1))
  fi
done < "$WORK/selected.tsv"

printf 'Fertig: %d aktualisiert, %d übersprungen, %d Fehler.\n' "$((COUNT - FAILED))" "$SKIPPED" "$FAILED"
[ "$FAILED" -eq 0 ]
