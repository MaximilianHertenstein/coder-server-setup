#!/usr/bin/env bash
# exam-workspaces.sh – alte Workspaces vor einer Klausur einfrieren und
# jeden Start sichtbar machen. Standardmäßig nur lesend.
#
# Aufruf:
#   ./tools/exam-workspaces.sh snapshot --out klausur.tsv
#   ./tools/exam-workspaces.sh status   --baseline klausur.tsv
#   ./tools/exam-workspaces.sh watch    --baseline klausur.tsv
#
# Der Snapshot enthält alle Workspaces, die vor der Klausur existieren.
# Wer danach einen davon startet, erscheint als ALARM mit Coder-Konto,
# IP, User-Agent und Build-Grund. Neue Prüfungs-Workspaces, die erst nach
# dem Snapshot angelegt werden, sind nicht enthalten und lösen keinen
# Alarm aus.
set -euo pipefail
umask 077

DEFAULT_CODER_URL="https://coder.ghse-unterricht.de"
COMMAND="${1:-}"
[ "$#" -gt 0 ] && shift || true

OUT=""
BASELINE=""
SINCE=""
INTERVAL=10
LOG=""
ONCE=0
APPLY=0
INCLUDE_SELF=0
declare -a IGNORE_USERS=()
declare -A OLD_NAME=()
declare -A OLD_OWNER=()
declare -A OLD_TEMPLATE=()
declare -A OLD_CREATED=()
declare -A SEEN_EVENTS=()
declare -A SEEN_RUNNING=()
ALERTS=0
LAST_EPOCH=0
LOOPS=0

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

die() {
  printf 'Fehler: %s\n' "$*" >&2
  exit 1
}

warn() {
  printf 'Warnung: %s\n' "$*" >&2
}

usage() {
  cat <<'EOF'
Friert vorhandene Workspaces als "alt" ein und meldet jeden Start.

Aufruf:
  exam-workspaces.sh snapshot [--out <datei>]
  exam-workspaces.sh status   --baseline <datei>
  exam-workspaces.sh watch    --baseline <datei> [Optionen]
  exam-workspaces.sh stop     --baseline <datei> [--apply]

Optionen:
  --out <datei>       Ziel des Snapshots (Default: exam-baseline.tsv)
  --baseline <datei>  Snapshot mit den alten Workspaces
  --since <zeit>      Überwachung ab RFC3339-Zeit (Default: Dateizeit
                      des Snapshots)
  --interval <sek>    Abfrageabstand für watch (Default: 10, min. 2)
  --log <datei>       Alarme zusätzlich in diese Datei schreiben (600)
  --once              watch: Exit 0 ohne Alarm, 1 mit Alarm, 2 bei Abfragefehler
  --ignore-user <u>   Starts dieses Coder-Kontos nicht melden (mehrfach)
  --apply             stop: wirklich stoppen (Default: Trockenlauf)
  --include-self      stop: auch Workspaces des eigenen Kontos stoppen
  -h, --help          Diese Hilfe

Umgebung:
  CODER_URL            Default: https://coder.ghse-unterricht.de
  CODER_SESSION_TOKEN  optional; sonst Session aus `coder login`

snapshot schreibt ID, Name, Besitzer, Template und Erstellzeit. Die
Dateizeit ist der Standardbeginn der Überwachung. Workspaces, die erst
nach dem Snapshot entstehen, gelten als Prüfungs-Workspaces und werden
nicht gemeldet.

watch ist lesend. Es fragt den Coder-Audit-Log ab und prüft zusätzlich
nach jeder sechsten Abfrage den Workspace-Status. Ein Alarm nennt Konto, IP,
User-Agent, Workspace, Besitzer und Build-Grund. Neue Workspaces sind
nicht betroffen.

stop stoppt alle alten Workspaces, die laufen oder starten. Ohne --apply
zeigt es nur, was passieren würde. Das eigene Konto bleibt geschützt;
--include-self hebt das auf. Danach watch starten.

Die Dateien enthalten personenbezogene Daten (Namen, IP-Adressen) und
gehören nicht ins Repository.
EOF
}

need_arg() {
  [ "$#" -ge 2 ] || die "Option $1 braucht einen Wert"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --out) need_arg "$@"; OUT="$2"; shift 2 ;;
    --baseline) need_arg "$@"; BASELINE="$2"; shift 2 ;;
    --since) need_arg "$@"; SINCE="$2"; shift 2 ;;
    --interval) need_arg "$@"; INTERVAL="$2"; shift 2 ;;
    --log) need_arg "$@"; LOG="$2"; shift 2 ;;
    --ignore-user) need_arg "$@"; IGNORE_USERS+=("$2"); shift 2 ;;
    --once) ONCE=1; shift ;;
    --apply) APPLY=1; shift ;;
    --include-self) INCLUDE_SELF=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unbekannte Option: $1 (--help)" ;;
  esac
done

case "${COMMAND}" in
  snapshot|status|watch|stop) ;;
  ""|-h|--help) usage; exit 0 ;;
  *) die "unbekannter Befehl: ${COMMAND} (--help)" ;;
esac

command -v curl > /dev/null 2>&1 || die "curl nicht gefunden"
command -v jq > /dev/null 2>&1 || die "jq nicht gefunden"

if [ "${COMMAND}" = "watch" ]; then
  [[ "${INTERVAL}" =~ ^[0-9]+$ ]] && [ "${INTERVAL}" -ge 2 ] && [ "${INTERVAL}" -le 300 ] \
    || die "--interval erwartet 2–300 Sekunden"
fi

load_auth() {
  local cfg="${CODER_CONFIG_DIR:-$HOME/.config/coderv2}"
  if [ -z "${CODER_URL:-}" ]; then
    if [ -r "${cfg}/url" ]; then
      CODER_URL="$(sed 's#^\(https\?://[^/]*\).*#\1#' "${cfg}/url")"
    else
      CODER_URL="${DEFAULT_CODER_URL}"
    fi
  fi
  [ -n "${CODER_URL:-}" ] || die "CODER_URL ist nicht gesetzt"
  CODER_URL="${CODER_URL%/}"

  if [ -z "${CODER_SESSION_TOKEN:-}" ]; then
    [ -r "${cfg}/session" ] || die "kein Token (CODER_SESSION_TOKEN oder coder login)"
    CODER_SESSION_TOKEN="$(cat "${cfg}/session")"
  fi
  [ -n "${CODER_SESSION_TOKEN}" ] || die "Token ist leer"

  printf 'header = "Coder-Session-Token: %s"\n' "${CODER_SESSION_TOKEN}" > "${WORK}/curl.cfg"
  unset CODER_SESSION_TOKEN
}

api() {
  curl -fsS --max-time 30 -K "${WORK}/curl.cfg" "$@"
}

# Holt alle Workspaces seitenweise als JSONL nach $1.
fetch_workspaces() {
  local out="$1" offset=0 total=0 returned=0 page
  : > "${out}" || return 1
  while :; do
    page="$(api "${CODER_URL}/api/v2/workspaces?limit=100&offset=${offset}")" || return 1
    total="$(jq -er '.count | numbers' <<< "${page}")" || return 1
    returned="$(jq -er '.workspaces | arrays | length' <<< "${page}")" || return 1
    jq -c '.workspaces[]' <<< "${page}" >> "${out}" || return 1
    offset=$((offset + returned))
    if [ "${returned}" -eq 0 ] || [ "${offset}" -ge "${total}" ]; then
      break
    fi
  done
}

workspace_rows() {
  jq -r '[.id, .name, .owner_name, .template_name, .latest_build.status,
    (.latest_build.id // "-"), (.next_start_at // "0001-01-01T00:00:00Z")] | @tsv' "$1"
}

write_snapshot() {
  local out="${OUT:-exam-baseline.tsv}" count
  [ -n "${out}" ] || die "--out ist leer"
  if [ -e "${out}" ]; then
    die "${out} existiert bereits; Snapshot nicht überschreiben"
  fi
  load_auth
  fetch_workspaces "${WORK}/workspaces.jsonl" || die "Workspaces nicht abrufbar"
  [ -s "${WORK}/workspaces.jsonl" ] || die "keine Workspaces im Snapshot"
  jq -r '[.id, .name, .owner_name, .template_name, .created_at] | @tsv' \
    "${WORK}/workspaces.jsonl" > "${WORK}/baseline.tsv"
  (set -o noclobber; cat "${WORK}/baseline.tsv" > "${out}") || die "Snapshot nicht schreibbar: ${out}"
  count="$(wc -l < "${out}")"
  printf 'Snapshot: %d alte Workspaces in %s\n' "${count}" "${out}"
  printf 'Überwachung ab Dateizeit: %s\n' "$(date -r "${out}" '+%Y-%m-%d %H:%M:%S %z')"
  printf 'Neue Workspaces erst danach anlegen; sie sind nicht im Snapshot.\n'
}

load_baseline() {
  [ -n "${BASELINE}" ] || die "--baseline fehlt"
  [ -r "${BASELINE}" ] || die "Baseline nicht lesbar: ${BASELINE}"
  local id name owner template created
  while IFS=$'\t' read -r id name owner template created; do
    [ -n "${id}" ] || continue
    [[ "${id}" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] \
      || die "ungültige Workspace-ID in ${BASELINE}: ${id}"
    OLD_NAME["${id}"]="${name}"
    OLD_OWNER["${id}"]="${owner}"
    OLD_TEMPLATE["${id}"]="${template}"
    OLD_CREATED["${id}"]="${created}"
  done < "${BASELINE}"
  [ "${#OLD_NAME[@]}" -gt 0 ] || die "Baseline ist leer: ${BASELINE}"
}

# Cursor erst nach vollständiger Abfrage verschieben, sonst fehlen bei
# einem Seitenfehler ältere Ereignisse beim nächsten Versuch.
process_audit_since() {
  local cutoff="$1" offset=0 total=0 returned=0 page rows stop=0 latest_epoch="${LAST_EPOCH}"
  local eid etime euser eip eua ewsid ewsname ereason ebuild eepoch
  while :; do
    page="$(api --get \
      --data-urlencode 'q=action:start resource_type:workspace_build' \
      --data 'limit=100' --data "offset=${offset}" \
      "${CODER_URL}/api/v2/audit")" || return 1
    total="$(jq -er '.count | numbers' <<< "${page}")" || return 1
    returned="$(jq -er '.audit_logs | arrays | length' <<< "${page}")" || return 1
    [ "${returned}" -gt 0 ] || break
    rows="$(jq -r '
      .audit_logs | reverse[]
      | [.id, .time, .user.username, .ip, .user_agent,
         .additional_fields.workspace_id, .additional_fields.workspace_name,
         .additional_fields.build_reason, .additional_fields.build_number]
      | map(if . == null or . == "" then "-" else . end) | @tsv
    ' <<< "${page}")" || return 1

    while IFS=$'\t' read -r eid etime euser eip eua ewsid ewsname ereason ebuild; do
      [ -n "${eid}" ] || continue
      eepoch="$(date -d "${etime}" +%s 2> /dev/null)" || return 1
      if [ "${eepoch}" -lt "${cutoff}" ]; then
        stop=1
        continue
      fi
      if [ "${eepoch}" -gt "${latest_epoch}" ]; then
        latest_epoch="${eepoch}"
      fi
      [ -z "${SEEN_EVENTS[${eid}]:-}" ] || continue
      SEEN_EVENTS["${eid}"]=1
      [ -n "${ewsid}" ] || continue
      [ -n "${OLD_NAME[${ewsid}]:-}" ] || continue

      local ignored=0 u
      for u in "${IGNORE_USERS[@]}"; do
        if [ -n "${u}" ] && [ "${euser}" = "${u}" ]; then
          ignored=1
        fi
      done
      [ "${ignored}" -eq 0 ] || continue

      alert_start "${etime}" "${euser}" "${eip}" "${eua}" "${ewsid}" "${ewsname}" "${ereason}" "${ebuild}"
    done <<< "${rows}"

    offset=$((offset + returned))
    if [ "${stop}" -eq 1 ] || [ "${offset}" -ge "${total}" ]; then
      break
    fi
  done
  LAST_EPOCH="${latest_epoch}"
}

emit_alert() {
  local line="$1"
  printf '\a%s\n' "${line}" >&2
  if [ -n "${LOG}" ]; then
    printf '%s\n' "${line}" >> "${LOG}" || die "Alarm konnte nicht in ${LOG} geschrieben werden"
  fi
  ALERTS=$((ALERTS + 1))
}

alert_start() {
  local etime="$1" euser="$2" eip="$3" eua="$4" ewsid="$5" ewsname="$6"
  local ereason="$7" ebuild="$8" when wname
  when="$(date -d "${etime}" '+%Y-%m-%d %H:%M:%S' 2> /dev/null || echo "${etime}")"
  wname="${OLD_NAME[${ewsid}]:-${ewsname}}"
  emit_alert "$(
    printf 'ALARM %s  Start eines alten Workspace\n' "${when}"
    printf '  Workspace: %s (%s, Besitzer: %s)\n' \
      "${wname}" "${OLD_TEMPLATE[${ewsid}]}" "${OLD_OWNER[${ewsid}]}"
    printf '  Konto: %s  IP: %s  Grund: %s  Build: %s\n' "${euser}" "${eip}" "${ereason}" "${ebuild}"
    [ "${eua}" = "-" ] || printf '  User-Agent: %s\n' "${eua}"
    printf '  Angelegt: %s  Workspace-ID: %s\n' "${OLD_CREATED[${ewsid}]}" "${ewsid}"
  )"
}

alert_running() {
  local id="$1" name="$2" owner="$3" template="$4" status="$5" build="$6" key line
  key="status:${id}:${build:-none}"
  [ -z "${SEEN_RUNNING[${key}]:-}" ] || return 0
  SEEN_RUNNING["${key}"]=1
  printf -v line 'ALARM %s  Alter Workspace läuft bereits: %s (%s, Besitzer: %s), Status: %s' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "${name}" "${template}" "${owner}" "${status}"
  emit_alert "${line}"
}

check_running() {
  local id name owner template status build next rows
  if ! fetch_workspaces "${WORK}/status.jsonl" || ! rows="$(workspace_rows "${WORK}/status.jsonl")"; then
    warn "Workspace-Status nicht abrufbar; Audit-Überwachung läuft weiter"
    return 1
  fi
  while IFS=$'\t' read -r id name owner template status build next; do
    [ -n "${id}" ] || continue
    [ -n "${OLD_NAME[${id}]:-}" ] || continue
    case "${status}" in
      running|starting|pending|stopping) alert_running "${id}" "${name}" "${owner}" "${template}" "${status}" "${build}" ;;
    esac
  done <<< "${rows}"
  return 0
}

status_cmd() {
  local id name owner template status build next rows count=0 running=0 autostart=0
  load_auth
  load_baseline
  fetch_workspaces "${WORK}/status.jsonl" || die "Workspaces nicht abrufbar"
  rows="$(workspace_rows "${WORK}/status.jsonl")" || die "Workspace-Status nicht lesbar"
  while IFS=$'\t' read -r id name owner template status build next; do
    [ -n "${id}" ] || continue
    [ -n "${OLD_NAME[${id}]:-}" ] || continue
    count=$((count + 1))
    case "${status}" in
      running|starting|pending|stopping)
        running=$((running + 1))
        printf 'LAEUFT   %s (%s, Besitzer: %s), Status: %s\n' \
          "${name}" "${template}" "${owner}" "${status}"
        ;;
    esac
    if [ -n "${next}" ] && [ "${next#0001-}" = "${next}" ]; then
      autostart=$((autostart + 1))
      printf 'AUTOSTART %s (%s, Besitzer: %s), nächster Start: %s\n' \
        "${name}" "${template}" "${owner}" "${next}"
    fi
  done <<< "${rows}"
  printf 'Alte Workspaces: %d, davon laufend/startend: %d, mit Autostart: %d\n' \
    "${count}" "${running}" "${autostart}"
  [ "${running}" -eq 0 ] || printf 'Vor der Klausur stoppen: exam-workspaces.sh stop --baseline %s --apply\n' "${BASELINE}"
}

watch_cmd() {
  local since_epoch now_epoch cutoff degraded=0
  load_auth
  load_baseline
  if [ -n "${LOG}" ]; then
    : >> "${LOG}"
    chmod 600 "${LOG}"
    printf '# Klausur-Überwachung %s, Baseline %s\n' \
      "$(date '+%Y-%m-%d %H:%M:%S %z')" "${BASELINE}" >> "${LOG}"
  fi

  if [ -n "${SINCE}" ]; then
    since_epoch="$(date -d "${SINCE}" +%s 2> /dev/null)" \
      || die "--since ist kein gültiges Datum: ${SINCE}"
  else
    since_epoch="$(date -r "${BASELINE}" +%s)"
  fi
  now_epoch="$(date +%s)"
  if [ "${since_epoch}" -gt "${now_epoch}" ]; then
    warn "--since liegt in der Zukunft; warte auf diesen Zeitpunkt"
  fi
  LAST_EPOCH="${since_epoch}"

  printf 'Überwache %d alte Workspaces ab %s, Abfrage alle %ds.\n' \
    "${#OLD_NAME[@]}" "$(date -d "@${since_epoch}" '+%Y-%m-%d %H:%M:%S %z')" "${INTERVAL}"
  printf 'Strg-C beendet. Neue Workspaces nach dem Snapshot sind nicht betroffen.\n'
  [ "${#IGNORE_USERS[@]}" -eq 0 ] || printf 'Ignoriere Konten: %s\n' "${IGNORE_USERS[*]}"

  check_running || degraded=1
  if ! process_audit_since "${since_epoch}"; then
    warn "Audit-Log nicht abrufbar; Statusprüfung bleibt aktiv"
    degraded=1
  fi

  if [ "${ONCE}" -eq 1 ]; then
    [ "${degraded}" -eq 0 ] || return 2
    [ "${ALERTS}" -eq 0 ] && return 0
    return 1
  fi

  while :; do
    sleep "${INTERVAL}"
    LOOPS=$((LOOPS + 1))
    cutoff=$((LAST_EPOCH - 1))
    [ "${cutoff}" -ge "${since_epoch}" ] || cutoff="${since_epoch}"
    if ! process_audit_since "${cutoff}"; then
      warn "Audit-Log nicht abrufbar; erneuter Versuch in ${INTERVAL}s"
    fi
    if [ $((LOOPS % 6)) -eq 0 ]; then
      check_running || true
    fi
  done
}

stop_cmd() {
  local id name owner template status build next self rows
  local -a todo=()
  load_auth
  load_baseline
  self="$(api "${CODER_URL}/api/v2/users/me" | jq -er '.username')" \
    || die "eigenes Konto nicht bestimmbar; nichts gestoppt"
  fetch_workspaces "${WORK}/status.jsonl" || die "Workspaces nicht abrufbar"
  rows="$(workspace_rows "${WORK}/status.jsonl")" || die "Workspace-Status nicht lesbar"
  while IFS=$'\t' read -r id name owner template status build next; do
    [ -n "${id}" ] || continue
    [ -n "${OLD_NAME[${id}]:-}" ] || continue
    case "${status}" in
      running|starting|pending)
        if [ "${owner}" = "${self}" ] && [ "${INCLUDE_SELF}" -eq 0 ]; then
          printf 'übersprungen (eigenes Konto): %s\n' "${name}" >&2
          continue
        fi
        todo+=("${id}"$'\t'"${name}"$'\t'"${owner}"$'\t'"${status}")
        ;;
    esac
  done <<< "${rows}"

  if [ "${#todo[@]}" -eq 0 ]; then
    printf 'Keine alten Workspaces laufen oder starten.\n'
    return 0
  fi

  printf 'Alt und aktiv: %d\n' "${#todo[@]}"
  local entry
  for entry in "${todo[@]}"; do
    IFS=$'\t' read -r id name owner status <<< "${entry}"
    printf '  %s (%s, Besitzer: %s), Status: %s\n' "${name}" "${id}" "${owner}" "${status}"
  done

  if [ "${APPLY}" -eq 0 ]; then
    printf 'Trockenlauf – nichts gestoppt. Mit --apply ausführen.\n'
    return 0
  fi

  local failed=0
  for entry in "${todo[@]}"; do
    IFS=$'\t' read -r id name owner status <<< "${entry}"
    printf 'stoppe %s … ' "${name}"
    if api -X POST -H 'Content-Type: application/json' \
        -d '{"transition":"stop"}' \
        "${CODER_URL}/api/v2/workspaces/${id}/builds" > /dev/null; then
      printf 'angefordert\n'
    else
      printf 'FEHLER\n'
      failed=$((failed + 1))
    fi
  done
  if [ "${failed}" -gt 0 ]; then
    die "${failed} Stop-Anforderung(en) fehlgeschlagen; Status erneut prüfen"
  fi
  printf 'Danach den Status prüfen und watch starten.\n'
}

case "${COMMAND}" in
  snapshot) write_snapshot ;;
  status) status_cmd ;;
  watch) watch_cmd ;;
  stop) stop_cmd ;;
esac
