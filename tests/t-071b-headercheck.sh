#!/bin/bash
# T-071b / B2-001: Backup-Headercheck (SIGPIPE + pipefail).
# Ein gueltiger SQL-Dump mit PostgreSQL-Header und >= 1 MB unkomprimiert muss
# HEADER_OK liefern; leer/ungueltig/ohne Header muss HEADER_FAIL liefern.
# Der grosse gueltige Dump darf insbesondere NICHT mit Exit 141 (SIGPIPE)
# fehlschlagen. Nur /tmp, keine Produktion.
set -euo pipefail

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

# Exakt die zwei Headercheck-Zeilen aus setup-coder.sh (backup.sh-Block).
headercheck_fixed() {
  local TMP="$1" HEADER
  HEADER="$(zcat "${TMP}" 2>/dev/null | head -c 4000 || true)"
  printf '%s' "${HEADER}" | grep -q "PostgreSQL database dump"
}

# Fixture 1: gueltiger Dump, unkomprimiert > 1 MB (Header in den ersten Bytes).
BIG_SQL="${WORK}/big.sql"
echo "-- PostgreSQL database dump" > "${BIG_SQL}"
head -c 1200000 /dev/zero | tr '\0' 'a' >> "${BIG_SQL}"
echo "" >> "${BIG_SQL}"
gzip -c "${BIG_SQL}" > "${BIG_SQL}.gz"
BIG_BYTES="$(stat -c %s "${BIG_SQL}")"
BIG_GZ_BYTES="$(stat -c %s "${BIG_SQL}.gz")"
echo "INFO: Fixture big.sql unkomprimiert=${BIG_BYTES} Bytes komprimiert=${BIG_GZ_BYTES} Bytes"
[ "${BIG_BYTES}" -ge 1048576 ] || { fail "Fixture kleiner als 1 MB"; }

# 1. Grosser gueltiger Dump muss OK sein (kein SIGPIPE-Fehlurteil, kein 141).
if headercheck_fixed "${BIG_SQL}.gz"; then
  pass "grosser gueltiger Dump (${BIG_BYTES} Bytes) = HEADER_OK"
else
  RC=$?
  [ "${RC}" -ne 141 ] || echo "INFO: Fehlschlag mit 141 (SIGPIPE) – B2-001 offen"
  fail "grosser gueltiger Dump (${BIG_BYTES} Bytes) abgewiesen (rc=${RC})"
fi

# 2. Repro-Beleg: die alte Einzeiler-Pipeline verwirft denselben Dump (141).
zcat "${BIG_SQL}.gz" 2>/dev/null | head -c 4000 | grep -q "PostgreSQL database dump" || OLD_RC=$?
OLD_RC="${OLD_RC:-0}"
# Hinweis: PIPESTATUS muss als ERSTES nach der Pipeline gelesen werden –
# schon "rc=$?" setzt es auf ein Element zurueck.
OLD_PS="$(bash -c 'zcat "$1" 2>/dev/null | head -c 4000 | grep -q "PostgreSQL database dump"; ps=("${PIPESTATUS[@]}"); echo "${ps[*]}"' _ "${BIG_SQL}.gz")"
echo "INFO: alte Pipeline gegen grossen Dump -> rc=${OLD_RC} pipestatus=(${OLD_PS}) (Erwartung: rc!=0, ein Element 141)"
if [ "${OLD_RC}" -ne 0 ]; then
  pass "alte Pipeline scheitert am grossen Dump (Repro bestaetigt, rc=${OLD_RC})"
else
  fail "alte Pipeline akzeptiert grossen Dump – Repro unguelig"
fi

# 3. Leerer Dump muss FAIL liefern.
printf '' | gzip > "${WORK}/empty.sql.gz"
if headercheck_fixed "${WORK}/empty.sql.gz"; then
  fail "leerer Dump akzeptiert"
else
  pass "leerer Dump = HEADER_FAIL"
fi

# 4. Ungueltiger Inhalt muss FAIL liefern.
printf 'das ist kein dump\n' | gzip > "${WORK}/invalid.sql.gz"
if headercheck_fixed "${WORK}/invalid.sql.gz"; then
  fail "ungueltiger Dump akzeptiert"
else
  pass "ungueltiger Dump = HEADER_FAIL"
fi

# 5. Fehlender Header (gross, aber ohne Headerzeile) muss FAIL liefern.
NOHEAD_SQL="${WORK}/nohead.sql"
head -c 1200000 /dev/zero | tr '\0' 'b' > "${NOHEAD_SQL}"
gzip -c "${NOHEAD_SQL}" > "${NOHEAD_SQL}.gz"
if headercheck_fixed "${NOHEAD_SQL}.gz"; then
  fail "Dump ohne Header akzeptiert"
else
  pass "Dump ohne Header = HEADER_FAIL"
fi

# 6. Statischer Guard: Fix in scripts/backup.sh vorhanden, alte Einzeiler-Form weg.
# Der Header steht in HEADER; geprueft wird per here-string (kein Pipe, weil
# pipefail + SIGPIPE bei grossen Dumps falsch rot waere).
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKUP="${REPO_ROOT}/scripts/backup.sh"
if grep -qF 'HEADER="$(zcat "${TMP}"' "${BACKUP}" \
  && grep -qF 'if ! grep -q "PostgreSQL database dump" <<< "${HEADER}"' "${BACKUP}" \
  && ! grep -qF 'if ! zcat "${TMP}" 2>/dev/null | head -c 4000 | grep -q' "${BACKUP}"; then
  pass "scripts/backup.sh enthaelt B2-001-Fix (kein Einzeiler-Headercheck)"
else
  fail "scripts/backup.sh enthaelt B2-001-Fix nicht (oder Einzeiler noch vorhanden)"
fi
if grep -qF 'for _src in "${SETUP_DIR}"/scripts/*.sh' "${REPO_ROOT}/setup-coder.sh"; then
  pass "Setup schreibt backup.sh per scripts/*.sh-Write-Managed-Schleife"
else
  fail "Setup schreibt scripts/*.sh nicht (Schleife fehlt)"
fi

# 7. Reihenfolge: Mindestplatz-Check VOR der .env-Kopie – bei voller Platte
# soll die klare Platz-Meldung (inkl. logger) kommen, kein stiller
# install-Abbruch unter set -e.
L_FREE=$(grep -nF 'MIN_FREE_BYTES=524288000' "${BACKUP}" | head -n1 | cut -d: -f1)
L_COPY=$(grep -nF 'coder.env.tmp.$$' "${BACKUP}" | head -n1 | cut -d: -f1)
if [ -n "${L_FREE}" ] && [ -n "${L_COPY}" ] && [ "${L_FREE}" -lt "${L_COPY}" ]; then
  pass "Platz-Check steht vor der .env-Kopie (${L_FREE} < ${L_COPY})"
else
  fail "Reihenfolge Platz-Check/.env-Kopie: free=${L_FREE:-keine} copy=${L_COPY:-keine}"
fi

# Zwei Sicherungen in derselben Sekunde müssen beide erhalten bleiben.
awk '/^TIMESTAMP=/{print;next} /^FINAL=/{f=1} f{print} f&&/^TMP=/{exit}' "${BACKUP}" > "${WORK}/name.sh"
# Der Zeitstempel darf nicht vor dem Backup-Lock entstehen.
L_STAMP=$(grep -n '^TIMESTAMP=' "${BACKUP}" | head -n1 | cut -d: -f1)
L_LOCK=$(grep -nF 'flock -w 300 9' "${BACKUP}" | head -n1 | cut -d: -f1)
if [ "$L_STAMP" -gt "$L_LOCK" ]; then
  pass "Backup-Name wird erst nach Erwerb des Locks vergeben"
else
  fail "Backup-Zeitstempel entsteht vor dem Lock"
fi
mkdir "${WORK}/backups"
if BACKUP_DIR="${WORK}/backups" bash -c '
  set -euo pipefail
  date() { echo 2026-01-01_010000; }
  source "$1"
  first=$FINAL
  printf first > "$FINAL"
  source "$1"
  [ "$first" != "$FINAL" ]
  printf second > "$FINAL"
  [ "$(cat "$first")" = first ]
' _ "${WORK}/name.sh"; then
  pass "zwei Backups mit identischer Uhrzeit überschreiben einander nicht"
else
  fail "Backup-Dateinamen kollidieren bei identischer Uhrzeit"
fi

# Ganzes Backup mit lokalem Ziel und synthetischem pg_dump.
mkdir "$WORK/lib" "$WORK/node-textfile"
cp "$REPO_ROOT/scripts/lib/coder-env.sh" "$WORK/lib/"
sed 's|/opt/coder|.|g' "$BACKUP" > "$WORK/backup.sh"
run_backup() {
  CODER_MAINTENANCE_LOCK_HELD=1 bash -c '
    cd "$1" || exit 1
    logger() { :; }
    df() { echo 999999999; }
    result=$2
    docker() { cat big.sql; return "$result"; }
    source ./backup.sh
  ' _ "$WORK" "$1" > "$WORK/backup.log" 2>&1
}
echo 'vorher' > "$WORK/backups/coder.env"
echo 'vorher' > "$WORK/node-textfile/coder_backup.prom"
printf 'POSTGRES_PASSWORD=abcdef\nGRAFANA_ADMIN_PASSWORD=synthetisch\n' > "$WORK/good"
cp "$WORK/good" "$WORK/.env"
if ! run_backup 42 && grep -qx vorher "$WORK/backups/coder.env" &&
    grep -qx vorher "$WORK/node-textfile/coder_backup.prom"; then
  pass "pg_dump-Fehler erhält die alte Zugangskopie und Erfolgsmetrik"
else
  fail "pg_dump-Fehler überschreibt die letzte Sicherung"
fi
for bad in fehlend leer doppelt symlink; do
  rm -f "$WORK/.env"
  case "$bad" in
    leer) : > "$WORK/.env" ;;
    doppelt) cat "$WORK/good" "$WORK/good" > "$WORK/.env" ;;
    symlink) ln -s good "$WORK/.env" ;;
  esac
  before=$(find "$WORK/backups" -name '*.sql.gz' | wc -l)
  if ! run_backup 0 && grep -q 'SQL-Dump gesichert' "$WORK/backup.log" &&
      [ "$(find "$WORK/backups" -name '*.sql.gz' | wc -l)" -eq "$((before + 1))" ] &&
      [ -z "$(find "$WORK/backups" -name '*.tmp.*')" ] &&
      grep -qx vorher "$WORK/backups/coder.env" && grep -qx vorher "$WORK/node-textfile/coder_backup.prom"; then
    pass ".env $bad: Dump bleibt erhalten, kein Erfolg und kein Überschreiben der letzten Kopie"
  else
    fail ".env $bad: Backup behandelt ungültige Quelle falsch"
  fi
done
rm "$WORK/.env"
cp "$WORK/good" "$WORK/.env"
if run_backup 0 && cmp -s "$WORK/good" "$WORK/backups/coder.env" &&
    [ "$(stat -c %a "$WORK/backups/coder.env")" = 600 ] &&
    grep -q '^coder_backup_last_success_timestamp_seconds [0-9]' "$WORK/node-textfile/coder_backup.prom"; then
  pass "vollständiges Backup erneuert Zugangskopie mit Modus 600 und Erfolgsmetrik"
else
  fail "vollständiges Backup fehlgeschlagen"
fi

if [ "${FAIL}" -eq 0 ]; then
  echo "T-071b: ALLE PRUEFUNGEN BESTANDEN"
else
  echo "T-071b: FEHLGESCHLAGEN"
fi
exit "${FAIL}"
