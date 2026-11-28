#!/usr/bin/env bash
# diagnose.sh – liest Workspaces und Provisioner-Jobs und gibt sie
# anonymisiert aus: Workspace- und Besitzer-IDs statt Namen, keine
# E-Mail-Adressen, keine Home-Verzeichnisse.
#
# Zweck: Der Betreiber führt das Skript mit seinem Login aus und kann die
# Ausgabe weitergeben, ohne personenbezogene Daten aus Coder zu teilen.
#
# Aufruf:
#   coder login https://coder.ghse-unterricht.de
#   ./tools/diagnose.sh                 # letzte 24 Stunden
#   ./tools/diagnose.sh --since 7d
#
# Das Skript liest nur. Es ändert keine Workspaces und keine Templates.
set -euo pipefail
umask 077

LIMIT=200
SINCE="24h"
FROM_JSON=""

die() {
  printf 'Fehler: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Liest Workspaces und Provisioner-Jobs und gibt sie anonymisiert aus.

Aufruf:
  diagnose.sh [--since 24h] [--limit 200]
  diagnose.sh --from-json <verzeichnis>

Optionen:
  --since <dauer>     Zeitfenster für Jobs, z. B. 24h, 7d (Standard: 24h)
  --limit <n>         Anzahl der Jobs, die geladen werden (Standard: 200)
  --from-json <dir>   Kein Netzzugriff: liest workspaces.json und jobs.json
                      aus <dir> (für Tests und Offline-Auswertung)
  -h, --help          Diese Hilfe

Voraussetzungen:
  coder (eingeloggt), jq. CODER_URL wird bei Bedarf aus der
  coder-Konfiguration gelesen.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --since) SINCE="${2:-}"; shift 2 ;;
    --limit) LIMIT="${2:-}"; shift 2 ;;
    --from-json) FROM_JSON="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unbekannte Option: $1 (--help)" ;;
  esac
done

[[ "$SINCE" =~ ^[0-9]+[smhd]$ ]] || die "--since erwartet z. B. 24h oder 7d, nicht '$SINCE'"
[[ "$LIMIT" =~ ^[0-9]+$ ]] || die "--limit erwartet eine Zahl"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

if [ -n "$FROM_JSON" ]; then
  [ -r "$FROM_JSON/workspaces.json" ] || die "$FROM_JSON/workspaces.json fehlt"
  [ -r "$FROM_JSON/jobs.json" ] || die "$FROM_JSON/jobs.json fehlt"
  cp "$FROM_JSON/workspaces.json" "$WORK/workspaces.json"
  cp "$FROM_JSON/jobs.json" "$WORK/jobs.json"
  CODER_URL="${CODER_URL:-https://example.invalid}"
else
  command -v coder >/dev/null || die "coder nicht gefunden"
  command -v jq >/dev/null || die "jq nicht gefunden"

  if [ -z "${CODER_URL:-}" ]; then
    cfg="${CODER_CONFIG_DIR:-$HOME/.config/coderv2}"
    if [ -r "$cfg/url" ]; then
      # Der gespeicherte Wert kann einen Pfad enthalten (z. B. /templates);
      # die API hängt /api/v2 direkt an den Host.
      CODER_URL="$(sed 's#^\(https\?://[^/]*\).*#\1#' "$cfg/url")"
    fi
  fi
  [ -n "${CODER_URL:-}" ] || die "CODER_URL ist nicht gesetzt"
  export CODER_URL

  coder list --all -o json > "$WORK/workspaces.json" \
    || die "coder list fehlgeschlagen (Login?)"
  coder provisioner jobs list -o json -l "$LIMIT" > "$WORK/jobs.json" \
    || die "coder provisioner jobs list fehlgeschlagen (Rechte? Login?)"
fi

NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
snum="${SINCE%?}"
sunit="${SINCE: -1}"
case "$sunit" in
  s) mult=1 ;;
  m) mult=60 ;;
  h) mult=3600 ;;
  d) mult=86400 ;;
esac
SINCE_TS="$(date -u -d "@$(( $(date +%s) - snum * mult ))" +%Y-%m-%dT%H:%M:%SZ)"

VERSION="unbekannt"
if [ -z "$FROM_JSON" ]; then
  VERSION="$(curl -fsS --max-time 10 "$CODER_URL/api/v2/buildinfo" 2>/dev/null \
    | jq -r '.version // empty' 2>/dev/null || true)"
  [ -n "${VERSION:-}" ] || VERSION="unbekannt"
fi

jq -r -n \
  --slurpfile ws "$WORK/workspaces.json" \
  --slurpfile jobs "$WORK/jobs.json" \
  --arg url "$CODER_URL" \
  --arg version "$VERSION" \
  --arg now "$NOW" \
  --arg since_ts "$SINCE_TS" \
  --arg since_label "$SINCE" '
  def redact($m):
    reduce ($m | to_entries[]) as $e (.;
      if (($e.key | length) >= 4) then (split($e.key) | join($e.value)) else . end)
    | gsub("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"; "<email>")
    | gsub("/home/[A-Za-z0-9._-]+"; "/home/<user>");

  def ts: if . == null then null else (.[0:19] + "Z") end;
  def dur($a; $b):
    if $a == null or $b == null then "-"
    else (((($b | ts | fromdateiso8601) - ($a | ts | fromdateiso8601)) | floor | tostring) + "s")
    end;
  def id8: if . == null then "-" else .[0:8] end;
  def clean($m): (. // "-") | redact($m) | gsub("\n"; " ") | .[0:200];

  ($ws[0]) as $w |
  ($jobs[0]) as $j |
  ($w | map(.template_name) | unique) as $tpl |
  ($w | map({key: .name, value: ("ws-" + .id[0:8])}) | from_entries) as $wsmap |
  ($w | map({key: .owner_name, value: ("user-" + .owner_id[0:8])}) | from_entries) as $usmap |
  ($j | map(select((.metadata.workspace_name // "") != "" and .metadata.workspace_id != null)
    | {key: .metadata.workspace_name, value: ("ws-" + .metadata.workspace_id[0:8])}) | from_entries) as $jmap |
  (($wsmap + $usmap + $jmap)
    | with_entries(select((.key | length) >= 4 and ((.key as $k | $tpl | index($k)) == null)))) as $map |
  ($w | group_by(.latest_build.status) | map({key: .[0].latest_build.status, value: length}) | from_entries) as $status |
  ($j | map(select((.created_at[0:19]) >= ($since_ts[0:19])))) as $jw |

  "# Coder-Diagnose",
  "",
  "- Server: \($url)",
  "- Coder-Version: \($version)",
  "- Erstellt (UTC): \($now)",
  "- Job-Zeitfenster: letzte \($since_label)",
  "",
  "## Workspaces",
  "",
  "- Gesamt: \($w | length)",
  ([ "running", "starting", "stopping", "stopped", "failed", "deleting", "deleted", "canceled" ][]
    | . as $s | "- \($s): \($status[$s] // 0)"),
  "",
  "## Fehlgeschlagene Workspaces",
  "",
  "| Workspace | Template | Build | Transition | Erstellt | Fehler |",
  "|---|---|---|---|---|---|",
  ($w[] | select(.latest_build.status == "failed")
    | "| ws-\(.id[0:8]) | \(.template_name) | \(.latest_build.id[0:8]) | \(.latest_build.transition) | \(.latest_build.created_at[0:19]) | \(.latest_build.job.error | clean($map)) |"),
  "",
  "## Provisioner",
  "",
  "- pending: \($j | map(select(.status == "pending")) | length)",
  "- running: \($j | map(select(.status == "running")) | length)",
  "- failed im Zeitfenster: \($jw | map(select(.status == "failed")) | length)",
  "",
  "## Fehlgeschlagene Jobs",
  "",
  "| Job | Workspace | Template | Typ | Transition | Erstellt | Dauer | Fehler |",
  "|---|---|---|---|---|---|---|---|",
  ($jw | map(select(.status == "failed")) | sort_by(.created_at) | reverse | .[0:30][]
    | "| \(.id[0:8]) | \(if .metadata.workspace_id == null then "-" else "ws-" + (.metadata.workspace_id[0:8]) end) | \(.metadata.template_name // "-") | \(.type // "-") | \(.metadata.workspace_build_transition // "-") | \(.created_at[0:19]) | \(dur(.started_at; .completed_at)) | \(.error | clean($map)) |"),
  "",
  "## Laufende und wartende Jobs",
  "",
  "| Job | Workspace | Template | Status | Erstellt | Wartezeit |",
  "|---|---|---|---|---|---|",
  ($j | map(select(.status == "pending" or .status == "running")) | sort_by(.created_at) | .[0:30][]
    | "| \(.id[0:8]) | \(if .metadata.workspace_id == null then "-" else "ws-" + (.metadata.workspace_id[0:8]) end) | \(.metadata.template_name // "-") | \(.status) | \(.created_at[0:19]) | \(dur(.created_at; $now)) |"),
  "",
  "## Hinweis",
  "",
  "Namen sind durch Workspace-IDs (ws-…) und Besitzer-IDs (user-…) ersetzt,",
  "E-Mail-Adressen und Home-Pfade sind entfernt. Diese Ausgabe enthält keine",
  "personenbezogenen Daten und kann weitergegeben werden."
' > "$WORK/out.md"

# jq schreibt auch für leere Tabellen die Kopfzeile; das ist gewollt.
cat "$WORK/out.md"
