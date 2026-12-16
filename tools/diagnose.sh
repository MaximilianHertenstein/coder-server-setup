#!/usr/bin/env bash
# diagnose.sh – liest Workspaces und Provisioner-Jobs und gibt sie
# ohne Namen aus: Workspace-IDs und feste Fehlerklassen statt freier Fehlertexte.
#
# Zweck: Der Betreiber führt das Skript mit seinem Login aus und kann die
# Ausgabe ohne Namen oder freie Fehlertexte weitergeben; IDs bleiben zuordenbar.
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
Liest Workspaces und Provisioner-Jobs ohne Namen oder freie Fehlertexte.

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
  coder, jq. CLI-Login oder CODER_URL und CODER_SESSION_TOKEN.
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

  # shellcheck source=tools/coder-login.inc.sh
  . "$(dirname "${BASH_SOURCE[0]}")/coder-login.inc.sh"
  load_coder_login

  coder list --all -o json > "$WORK/workspaces.json" 2>/dev/null \
    || die "coder list fehlgeschlagen (Login?)"
  # Coder 2.38 meldet leere Joblisten auch mit -o json als Klartext.
  coder provisioner jobs list -o json -l "$LIMIT" 2>/dev/null \
    | sed 's/^No provisioner jobs found$/[]/' > "$WORK/jobs.json" \
    || die "coder provisioner jobs list fehlgeschlagen (Rechte? Login?)"
  unset CODER_SESSION_TOKEN
fi

for file in workspaces jobs; do
  jq -se 'length == 1 and (.[0] | type == "array")' "$WORK/$file.json" > /dev/null 2>&1 \
    || die "Ungültige oder fehlende Liste in $file.json"
done

NOW="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
snum=$((10#${SINCE%?}))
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
  VERSION="$(curl -q -fsS --max-time 10 "$CODER_URL/api/v2/buildinfo" 2>/dev/null \
    | jq -r '.version // empty' 2>/dev/null || true)"
  [ -n "${VERSION:-}" ] || VERSION="unbekannt"
fi

# Nur den Serverursprung teilen. Die CLI kann intern eine vollständige URL
# verwenden, deren Nutzerinfo, Pfad, Query oder Fragment privat sein können.
REPORT_ORIGIN="unbekannt"
case "$CODER_URL" in
  http://*|https://*)
    authority="${CODER_URL#*://}"
    authority="${authority%%[/?#]*}"
    REPORT_ORIGIN="${CODER_URL%%://*}://${authority##*@}"
    ;;
esac

jq -r -n \
  --slurpfile ws "$WORK/workspaces.json" \
  --slurpfile jobs "$WORK/jobs.json" \
  --arg url "$REPORT_ORIGIN" \
  --arg version "$VERSION" \
  --arg now "$NOW" \
  --arg since_ts "$SINCE_TS" \
  --arg since_label "$SINCE" '
  # Nur Konstanten ausgeben: Regex-Ersetzungen können unbekannte Namen,
  # Dateiinhalte und Secrets in einem beliebigen Fehlertext nicht ausschließen.
  def error_class:
    if . == null or . == "" then "-"
    elif test("pull access denied|manifest unknown"; "i") then "image_pull"
    elif test("out of memory|oomkill"; "i") then "out_of_memory"
    elif test("connection refused"; "i") then "connection_refused"
    elif test("deadline exceeded|timed out"; "i") then "timeout"
    elif test("terraform apply"; "i") then "terraform_apply"
    else "other (Rohtext nur lokal prüfen)" end;

  def ts: if . == null then null else (.[0:19] + "Z") end;
  def dur($a; $b):
    if $a == null or $b == null then "-"
    else (((($b | ts | fromdateiso8601) - ($a | ts | fromdateiso8601)) | floor | tostring) + "s")
    end;

  ($ws[0]) as $w |
  ($jobs[0]) as $j |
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
     | "| ws-\(.id[0:8]) | \(.template_name) | \(.latest_build.id[0:8]) | \(.latest_build.transition) | \(.latest_build.created_at[0:19]) | \(.latest_build.job.error | error_class) |"),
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
     | "| \(.id[0:8]) | \(if .metadata.workspace_id == null then "-" else "ws-" + (.metadata.workspace_id[0:8]) end) | \(.metadata.template_name // "-") | \(.type // "-") | \(.metadata.workspace_build_transition // "-") | \(.created_at[0:19]) | \(dur(.started_at; .completed_at)) | \(.error | error_class) |"),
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
  "Workspace-Namen sind durch IDs (ws-…) ersetzt. Freie Fehlertexte werden",
  "nicht ausgegeben, nur feste Fehlerklassen. IDs bleiben zuordenbar;",
  "die Ausgabe ist pseudonymisiert, nicht vollständig anonym. Rohlogs bleiben lokal."
' > "$WORK/out.md"

# jq schreibt auch für leere Tabellen die Kopfzeile; das ist gewollt.
cat "$WORK/out.md"
