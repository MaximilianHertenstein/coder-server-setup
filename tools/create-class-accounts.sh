#!/usr/bin/env bash
# create-class-accounts.sh – legt Coder-Konten für eine Klasse an und
# erzeugt ein druckbares PDF mit Benutzername, E-Mail und Passwort.
#
# Aufruf:
#   CODER_URL=https://coder.ghse-unterricht.de \
#   CODER_SESSION_TOKEN=... \
#   ./tools/create-class-accounts.sh --class 10a --count 25
#
# Der Token braucht Owner-Rechte (Konten anlegen, Passwörter setzen).
# Er wird nur für den Lauf benötigt und sollte kurzlebig sein.
set -euo pipefail
umask 077
# shellcheck source=tools/class-accounts.inc.sh
. "$(dirname "${BASH_SOURCE[0]}")/class-accounts.inc.sh"

DEFAULT_EMAIL_DOMAIN="ghse.de"
PASSWORD_LENGTH=14
PASSWORD_CHARSET="A-HJ-NP-Za-km-z2-9"

CLASS=""
COUNT=""
EMAIL_DOMAIN="$DEFAULT_EMAIL_DOMAIN"
RESET=0
DRY_RUN=0
OUT_DIR="$PWD"

usage() {
  cat <<'EOF'
Legt Coder-Konten für eine Klasse an und erzeugt ein PDF mit Zugangsdaten.

Aufruf:
  create-class-accounts.sh [Optionen]
  create-class-accounts.sh --class <name> --count <n> [Optionen]

Ohne --class/--count fragt das Skript interaktiv nach Klassenname und Anzahl.

Optionen:
  --class <name>        Klassenname, z. B. 10a (sonst Abfrage)
  --count <n>           Anzahl der Schülerinnen und Schüler (sonst Abfrage)
  --email-domain <d>    Domain der E-Mail-Adressen
                        (Default: ghse.de)
  --reset               Bei vorhandenen Konten ein neues Passwort setzen
                        (ohne --reset werden vorhandene Konten übersprungen)
  --dry-run             Nichts anlegen, nur ein Vorschau-PDF erzeugen
  --out <dir>           Zielverzeichnis für das PDF (Default: aktuell)
  -h, --help            Diese Hilfe

Umgebung:
  CODER_URL             Default: https://coder.ghse-unterricht.de
  CODER_SESSION_TOKEN   optional; wird sonst beim Start abgefragt

Erzeugte Namen: <klasse>-01, <klasse>-02, ...
E-Mails:        <name>@<email-domain>
Passwörter:     14 Zeichen, ohne 0/O, 1/l/I
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --class)
      need_arg "$@"
      CLASS="$2"
      shift 2
      ;;
    --count)
      need_arg "$@"
      COUNT="$2"
      shift 2
      ;;
    --email-domain)
      need_arg "$@"
      EMAIL_DOMAIN="$2"
      shift 2
      ;;
    --reset)
      RESET=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --out)
      need_arg "$@"
      OUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "Unbekannte Option: $1 (--help)"
      ;;
    *)
      if [ -z "$CLASS" ]; then
        CLASS="$1"
      elif [ -z "$COUNT" ]; then
        COUNT="$1"
      else
        die "Zu viele Argumente: $1 (--help)"
      fi
      shift
      ;;
  esac
done

command -v typst > /dev/null 2>&1 \
  || die "typst fehlt (für das PDF). Installation: https://typst.app/"

if [ "$DRY_RUN" -eq 0 ]; then
  command -v curl > /dev/null 2>&1 || die "curl fehlt"
  command -v jq > /dev/null 2>&1 || die "jq fehlt"
fi

read_class

if [ -z "$COUNT" ]; then
  if [ -t 0 ]; then
    while :; do
      IFS= read -r -p "Anzahl der Schülerinnen und Schüler: " COUNT || die "Abgebrochen."
      [[ "$COUNT" =~ ^[0-9]+$ ]] || { warn "Bitte eine Zahl eingeben."; continue; }
      COUNT=$((10#$COUNT))
      [ "$COUNT" -ge 1 ] && [ "$COUNT" -le 200 ] && break
      warn "Bitte eine Zahl zwischen 1 und 200 eingeben."
    done
  else
    die "Anzahl fehlt (--count) und stdin ist kein Terminal"
  fi
else
  [[ "$COUNT" =~ ^[0-9]+$ ]] || die "Anzahl '$COUNT' ist keine Zahl"
  COUNT=$((10#$COUNT))
  [ "$COUNT" -ge 1 ] && [ "$COUNT" -le 200 ] \
    || die "Anzahl muss zwischen 1 und 200 liegen"
fi

EMAIL_DOMAIN=${EMAIL_DOMAIN,,}
[[ "$EMAIL_DOMAIN" =~ ^[a-z0-9.-]+\.[a-z]{2,}$ ]] \
  || die "E-Mail-Domain '$EMAIL_DOMAIN' ist ungültig"

mkdir -p "$OUT_DIR" || die "Zielverzeichnis '$OUT_DIR' lässt sich nicht anlegen"

class_workdir
ROWS_ALL="$TMPDIR/rows-all.tsv"
ROWS_OK="$TMPDIR/rows-ok.tsv"
TYP="$TMPDIR/accounts.typ"
CHECK_PDF="$TMPDIR/check.pdf"
: > "$ROWS_OK"

# Passwörter bleiben in der geschützten TSV-Datei, außerhalb des Typst-Quelltexts.
cat > "$TYP" <<'TYP'
#let accounts = csv(sys.inputs.rows, delimiter: "\t")
#let cls = sys.inputs.cls
#let url = sys.inputs.url
#set page(
  paper: "a4",
  margin: (x: 1.4cm, y: 1.2cm),
  footer: context [
    #grid(
      columns: (1fr, auto),
      align: (left, right),
      [#text(size: 7pt, fill: luma(120))[Passwort beim ersten Login ändern. Nach dem Verteilen löschen.]],
      [#text(size: 7.5pt, fill: luma(135))[Seite #counter(page).display()]],
    )
  ],
)
#set text(font: "DejaVu Sans", size: 9.5pt, hyphenate: false)
#set par(justify: false)

#let accent = rgb("#22456b")
#let mono(it, sz: 9pt, wt: "regular", fill-color: black) = text(
  font: "DejaVu Sans Mono", size: sz, weight: wt, fill: fill-color, it,
)
#let cred(u, e, p) = grid(
  columns: (1fr,),
  row-gutter: 3pt,
  [#mono(u, sz: 12.5pt, wt: "bold")],
  [#mono(e, sz: 8.6pt, fill-color: luma(60))],
  [#text(size: 6.8pt, fill: luma(110), tracking: 0.4pt)[PASSWORT] #h(4pt) #mono(p, sz: 11.5pt)],
)
#let card(u, e, p, stretch: false) = {
  let body = if stretch {
    align(center + horizon)[#cred(u, e, p)]
  } else {
    cred(u, e, p)
  }
  block(
    width: 100%,
    height: if stretch { 100% } else { auto },
    inset: (x: 10pt, y: 11pt),
    radius: 3pt,
    stroke: 0.6pt + luma(155),
  )[#body]
}
#let header = [
  #align(center)[#text(size: 15pt, weight: "bold", fill: accent)[Coder-Zugänge Klasse #cls]]
  #v(2pt)
  #align(center)[#text(size: 8pt, fill: luma(95))[#accounts.len() Konten · #sys.inputs.datum · #url]]
  #if sys.inputs.preview == "1" {
    v(4pt)
    align(center, text(size: 8.5pt, fill: rgb("#b00020"), weight: "bold")[VORSCHAU – keine Konten angelegt])
  }
]
#for (index, group) in accounts.chunks(16).enumerate() {
  if index > 0 { pagebreak() }
  let full = group.len() == 16
  let cards = grid(
    columns: (1fr, 1fr), column-gutter: 14pt,
    rows: if full { (1fr,) * 8 } else { (auto,) },
    row-gutter: if full { 16pt } else { 18pt },
    ..group.map(row => card(..row, stretch: full)),
  )
  if full {
    block(height: 100%, grid(rows: (auto, 1fr), [#header #v(8pt)], cards))
  } else {
    header
    v(10pt)
    cards
  }
}
TYP

compile_pdf() {
  typst compile --input "rows=${1##*/}" --input "cls=$CLASS" --input "url=$CODER_URL" \
    --input "datum=$(date '+%d.%m.%Y')" --input "preview=$DRY_RUN" "$TYP" "$CHECK_PDF" >/dev/null
}

width=2
[ "${#COUNT}" -gt "$width" ] && width=${#COUNT}

# Ein Zufallsstrom pro Klasse. Bei zu wenig Zeichen vor jedem API-Aufruf abbrechen.
for ((i=1; i<=COUNT; i++)); do
  printf -v user '%s-%0*d' "$CLASS" "$width" "$i"
  IFS= read -r -N "$PASSWORD_LENGTH" pw || die "Passwort konnte nicht erzeugt werden"
  printf '%s\t%s@%s\t%s\n' "$user" "$user" "$EMAIL_DOMAIN" "$pw"
done < <(LC_ALL=C tr -dc "$PASSWORD_CHARSET" < /dev/urandom) > "$ROWS_ALL"

# Typst vor jedem Serverzugriff testen: ein kaputtes PDF darf nicht erst
# nach dem Anlegen der Konten auffallen.
compile_pdf "$ROWS_ALL" || die "PDF-Vorschau konnte nicht erzeugt werden (typst)"

created=0
skipped=0
failed=0

if [ "$DRY_RUN" -eq 0 ]; then
  class_login
  ORG=$(jq -er '.organization_ids[0] | strings | select(length > 0)' "$BODY") || die "Keine Organisation im Benutzerkonto gefunden"
  while IFS=$'\t' read -r user email pw; do
    code=$(api GET "/api/v2/users/$user")
    case "$code" in
      200)
        if [ "$RESET" -eq 0 ]; then
          warn "Existiert bereits, übersprungen: $user (--reset setzt ein neues Passwort)"
          skipped=$((skipped + 1))
          continue
        fi
        if ! target=$(class_targets "$user") || [ -z "$target" ]; then
          warn "Passwort für $user nicht geändert: Konto nicht eindeutig als Klassenkonto erkannt."
          failed=$((failed + 1))
          continue
        fi
        IFS=$'\t' read -r id user email <<< "$target"
        payload=$(printf '%s' "$pw" | jq -Rs '{password:.}')
        code=$(api PUT "/api/v2/users/$id/password" "$payload")
        if [ "$code" != 204 ] && [ "$code" != 200 ]; then
          warn "Passwort für $user nicht gesetzt (HTTP $code)"
          failed=$((failed + 1))
          continue
        fi
        ;;
      404)
        num=${user##*-}
        payload=$(printf '%s' "$pw" | jq -Rs \
          --arg email "$email" \
          --arg username "$user" \
          --arg name "$CLASS $num" \
          --arg org "$ORG" \
          '{email:$email, username:$username, name:$name, password: .,
            login_type:"password", user_status:"active",
            roles:["member"], organization_ids:[$org]}')
        code=$(api POST /api/v2/users "$payload")
        if [ "$code" != 201 ] && [ "$code" != 200 ]; then
          warn "Konto $user nicht angelegt (HTTP $code)"
          failed=$((failed + 1))
          continue
        fi
        ;;
      000)
        warn "Coder-Server für $user nicht erreichbar"
        failed=$((failed + 1))
        continue
        ;;
      *)
        warn "Abfrage für $user fehlgeschlagen (HTTP $code)"
        failed=$((failed + 1))
        continue
        ;;
    esac
    printf '%s\t%s\t%s\n' "$user" "$email" "$pw" >> "$ROWS_OK"
    created=$((created + 1))
  done < "$ROWS_ALL"
else
  ROWS_OK=$ROWS_ALL
  created=$COUNT
fi

if [ ! -s "$ROWS_OK" ]; then
  if [ "$failed" -eq 0 ]; then
    printf 'Klasse %s: %d vorhandene Konten, keine neuen. Kein PDF erzeugt.\n' \
      "$CLASS" "$skipped"
    printf 'Mit --reset neue Passwörter setzen und ein PDF erzeugen.\n'
    exit 0
  fi
  warn "Keine Konten in der PDF – es wurde kein PDF erzeugt."
  exit 1
fi

# Nur bei übersprungenen Konten, Fehlern oder abweichender E-Mail neu setzen.
if ! cmp -s "$ROWS_ALL" "$ROWS_OK"; then
  compile_pdf "$ROWS_OK" || die "PDF konnte nicht erzeugt werden (typst)"
fi
PDF=$(mktemp --suffix=.pdf "$OUT_DIR/coder-zugaenge-${CLASS}-$(date '+%Y-%m-%d_%H%M%S')-XXXXXX")
cat "$CHECK_PDF" > "$PDF" || { rm -f -- "$PDF"; die "PDF konnte nicht gespeichert werden"; }

if [ "$DRY_RUN" -eq 1 ]; then
  printf 'Vorschau: %d Konten geplant, keine angelegt.\n' "$created"
else
  printf 'Klasse %s: %d angelegt/neu gesetzt, %d übersprungen, %d fehlgeschlagen.\n' \
    "$CLASS" "$created" "$skipped" "$failed"
fi
printf 'PDF: %s\n' "$PDF"
printf 'Hinweis: Das PDF enthält Klartext-Passwörter (Dateirechte 600). Nach dem Verteilen löschen.\n'

[ "$failed" -eq 0 ] || exit 1
