#!/bin/bash
# =============================================================
#  mac-cleaner.sh – pregled i bezbjedno čišćenje prostora na Macu
#
#  Upotreba:
#    ./mac-cleaner.sh                 pregled (DRY RUN) – ništa se ne briše
#    ./mac-cleaner.sh --clean         pregled, pa čišćenje uz potvrdu
#    ./mac-cleaner.sh --clean --yes   sigurna grupa bez pitanja; stavke iz
#                                     „pregledaj” se uvijek pitaju pojedinačno
#    ./mac-cleaner.sh --all           briše SVE što skripta zna da očisti, bez
#                                     pitanja (to koristi aplikacija)
#    --days N                         node_modules samo iz projekata koje
#                                     nisi dirao N+ dana (podrazumijevano 30)
#
#  Sigurnost:
#    • radi samo unutar tvog home foldera i odbija da radi kao root (sudo)
#    • NIKAD ne dira: iPhone backupe, Messages, Mail, Photos, dokumente,
#      Xcode Archives, Docker kontejnere i volume-e
#    • instalere (.dmg/.pkg) iz Downloads premješta u Kantu – mogu se vratiti
#    • preskače keš aplikacija koje su upaljene
#    • node_modules dira samo u pravim projektima (pored je package.json),
#      ne u skrivenim folderima, aplikacijama ni VS Code ekstenzijama
#    • spisak obrisanog ide u ~/Library/Logs/mac-cleaner/
#
#  Savjet: daj Terminalu Full Disk Access (System Settings → Privacy &
#  Security → Full Disk Access) da vidi Kantu, Mail i Messages.
# =============================================================

set -u
umask 077
export LC_NUMERIC=C

TAB=$'\t'
fail() { printf '%s\n' "$*" >&2; exit 1; }

# ---------- opcije ----------

MODE=dry; YES=0; ALL=0; MACHINE=0; NM_DAYS=30
while [ $# -gt 0 ]; do
  case "$1" in
    --clean)  MODE=clean ;;
    --yes|-y) YES=1 ;;
    --all)    MODE=clean; YES=1; ALL=1 ;;
    --machine) MACHINE=1 ;;
    --days)   NM_DAYS="${2:-}"; [ $# -gt 1 ] && shift ;;
    -h|--help)
      awk 'NR>2 && /^#/ { if ($0 ~ /=====/) exit; sub(/^# ?/, ""); print; next } NR>2 { exit }' "$0"
      exit 0 ;;
    *) fail "Nepoznata opcija: $1   (pomoć: $0 --help)" ;;
  esac
  shift
done

case "$NM_DAYS" in ''|*[!0-9]*) fail "--days traži broj dana, npr. --days 60" ;; esac

# ---------- provjere prije bilo čega ----------

[ "$(uname -s)" = Darwin ] || fail "Ova skripta radi samo na macOS-u."
[ "$(id -u)" -ne 0 ]       || fail "Ne pokreći je sa sudo – ne treba joj root, a ovako je bezbjednije."

H="${HOME%/}"
case "$H" in
  ''|/|/var/root|/private/var/root|/System|/System/*) fail "HOME ($HOME) nije ispravan, prekidam." ;;
esac
{ [ -d "$H" ] && [ -O "$H" ]; } || fail "HOME ($H) ne postoji ili nije tvoj, prekidam."

# pokrenuto iz aplikacije (Finder) PATH je skraćen – dodaj uobičajena mjesta za alate
NVM_BIN=$(ls -d "$H"/.nvm/versions/node/*/bin 2>/dev/null | tail -1)
for d in /opt/homebrew/bin /opt/homebrew/sbin /usr/local/bin "$H/.cargo/bin" "$H/go/bin" /usr/local/go/bin \
         "$H/Library/pnpm" "$H/.volta/bin" "$NVM_BIN" /Applications/Docker.app/Contents/Resources/bin; do
  [ -n "$d" ] && [ -d "$d" ] || continue
  case ":$PATH:" in *":$d:"*) ;; *) PATH="$PATH:$d" ;; esac
done
export PATH

TMP=$(mktemp -d "${TMPDIR:-/tmp}/mac-cleaner.XXXXXX") || fail "Ne mogu da napravim privremeni folder."
trap 'rm -rf "$TMP"' EXIT
trap 'printf "\n%s\n" "Prekinuto." >&2; exit 130' INT TERM

if [ -t 1 ]; then
  B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; D=$'\033[2m'; N=$'\033[0m'
else
  B=; G=; Y=; C=; D=; N=
fi

# ---------- pomoćne funkcije ----------

human() { awk -v k="${1:-0}" 'BEGIN{if(k<0)k=0;split("KB MB GB TB",u," ");i=1;while(k>=1024&&i<4){k/=1024;i++};printf "%.1f %s",k,u[i]}'; }
free_kb() { df -k / | awk 'NR==2{print $4}'; }
has() { command -v "$1" >/dev/null 2>&1; }
tilde() { case "$1" in "$H"/*) printf '~/%s' "${1#"$H"/}" ;; *) printf '%s' "$1" ;; esac; }

# linije za aplikaciju (samo sa --machine)
emit() { [ "$MACHINE" -eq 1 ] && printf '@%s\n' "$*"; return 0; }

status()       { emit STATUS "$1"; [ -t 2 ] && printf '\r\033[K%s→ mjerim: %s%s' "$D" "$1" "$N" >&2; return 0; }
clear_status() { [ -t 2 ] && printf '\r\033[K' >&2; return 0; }

# zbir veličina (KB) za sve postojeće putanje
size_kb() {
  local p s t=0
  for p in "$@"; do
    [ -n "$p" ] && [ -e "$p" ] || continue
    s=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
    t=$((t + ${s:-0}))
  done
  echo "$t"
}

# zbir veličina za putanje iz fajla (jedna po liniji)
size_list_kb() {
  [ -s "$1" ] || { echo 0; return; }
  tr '\n' '\0' < "$1" | xargs -0 du -sk 2>/dev/null | awk '{s+=$1} END{print s+0}'
}

# putanja mora biti unutar $HOME, bez ".." trikova
in_home() {
  case "$1" in "$H"/?*) ;; *) return 1 ;; esac
  case "$1" in */../*|*/..|*/./*) return 1 ;; esac
  return 0
}

# obriši SADRŽAJ foldera (sam folder ostaje)
empty_dir() {
  in_home "$1" || return 0
  { [ -d "$1" ] && [ ! -L "$1" ]; } || return 0
  find "$1" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null
  return 0
}

# obriši folder/fajl
remove_path() {
  in_home "$1" || return 0
  { [ -e "$1" ] || [ -L "$1" ]; } || return 0
  rm -rf "$1" 2>/dev/null
  return 0
}

# premjesti fajl u Kantu (može se vratiti)
to_trash() {
  local f=$1 base dest
  in_home "$f" || return 1
  if has trash && trash "$f" >/dev/null 2>&1 && [ ! -e "$f" ]; then return 0; fi
  base=${f##*/}; dest="$H/.Trash/$base"
  [ -e "$dest" ] && dest="$H/.Trash/${base%.*} $(date +%H%M%S).${base##*.}"
  mv -n "$f" "$dest" 2>/dev/null && [ ! -e "$f" ]
}

ask() {   # ask "pitanje" → 0 ako je odgovor da
  local a=""
  printf '%s' "$1"
  [ -t 0 ] && { IFS= read -r a || a=""; }
  case "$a" in d|D|da|Da|DA|y|Y|yes) return 0 ;; esac
  return 1
}

# ---------- upaljene aplikacije ----------

WATCH_APPS="Safari,Google Chrome,Firefox,Arc,Brave Browser,Microsoft Edge,Slack,Discord,Visual Studio Code,Cursor,Xcode,Android Studio"
app_running() { pgrep -f "/$1\\.app/Contents/MacOS/" >/dev/null 2>&1; }
running_apps() {
  local IFS=',' a out=""
  for a in $WATCH_APPS; do app_running "$a" && out="${out:+$out, }$a"; done
  printf '%s' "$out"
}

# imena foldera u ~/Library/Caches koja pripadaju upaljenim aplikacijama
cache_skip_names() {
  has lsappinfo || return 0
  lsappinfo list 2>/dev/null | sed -n 's/.*bundleID="\([^"]*\)".*/\1/p' | while IFS= read -r id; do
    printf '%s\n' "$id"
    case "$id" in
      com.google.Chrome)     echo "Google" ;;
      com.brave.Browser)     echo "BraveSoftware" ;;
      org.mozilla.firefox)   echo "Firefox" ;;
      com.microsoft.edgemac) echo "Microsoft Edge" ;;
    esac
  done | sort -u
}

# keš u ~/Library/Caches koji se nikad ne dira (iCloud, preuzimanja u toku)
CACHE_KEEP="CloudKit com.apple.bird com.apple.cloudd com.apple.nsurlsessiond com.apple.iCloudHelper"
cache_keep() { case " $CACHE_KEEP " in *" $1 "*) return 0 ;; esac; return 1; }

# ---------- spisak stavki ----------
# grupa 1 = sigurno, grupa 2 = pregledaj (pita se svaka posebno)

CNT=0
reg() {   # reg <id> <grupa> <kb> <naziv> <napomena>
  [ "${3:-0}" -gt 1024 ] 2>/dev/null || return 0   # ignoriši < 1 MB
  IT_ID[$CNT]=$1; IT_GRP[$CNT]=$2; IT_KB[$CNT]=$3; IT_LBL[$CNT]=$4; IT_NOTE[$CNT]=$5; IT_SEL[$CNT]=0
  CNT=$((CNT + 1))
}
manual() {  # samo informativno – skripta ovo ne briše
  [ "${2:-0}" -gt 1024 ] 2>/dev/null || return 0
  printf '%s\t%s\t%s\n' "$2" "$1" "$3" >> "$TMP/manual"
}
note() { printf '%s\n' "$1" >> "$TMP/notes"; }
idx_of() {
  local i=0
  while [ $i -lt $CNT ]; do [ "${IT_ID[$i]}" = "$1" ] && { echo $i; return 0; }; i=$((i + 1)); done
  return 1
}
group_rows() {
  local i=0
  while [ $i -lt $CNT ]; do
    [ "${IT_GRP[$i]}" = "$1" ] && printf '%s\t%s\n' "${IT_KB[$i]}" "$i"
    i=$((i + 1))
  done | sort -nr | cut -f2
}

# =============================================================
#  MJERENJE
# =============================================================

: > "$TMP/manual"; : > "$TMP/notes"

echo
if [ "$MODE" = dry ]; then
  echo "${B}🧹 Mac cleaner${N}  ${D}pregled – ništa se ne briše${N}"
else
  echo "${B}🧹 Mac cleaner${N}  ${D}čišćenje – sve se prvo pita${N}"
fi
read -r DISK_TOTAL DISK_FREE < <(df -k / | awk 'NR==2{print $2, $4}')
echo "Disk: $(human "$DISK_TOTAL"), slobodno: ${B}$(human "$DISK_FREE")${N}"

NO_FDA=0
for p in "$H/.Trash" "$H/Library/Messages" "$H/Library/Mail"; do
  if [ -d "$p" ] && ! ls "$p" >/dev/null 2>&1; then NO_FDA=1; fi
done
if [ "$NO_FDA" -eq 1 ]; then
  echo "${Y}⚠ Nema Full Disk Access – Kanta, Mail i Messages neće biti izmjereni.${N}"
  emit WARN fda
fi

# ---------- 1) sigurno ----------

status "Kanta"
reg trash 1 "$(size_kb "$H/.Trash")" "Kanta za smeće" "trajno prazni Kantu"
status "logovi"
reg logs 1 "$(size_kb "$H/Library/Logs")" "Logovi (~/Library/Logs)" "logovi i izvještaji o padu aplikacija"
status "Xcode DerivedData"
reg derived 1 "$(size_kb "$H/Library/Developer/Xcode/DerivedData")" "Xcode DerivedData" \
  "Xcode ga ponovo napravi pri sljedećem buildu"

# keš alata – ako je unutar ~/Library/Caches, oduzima se od „ostalog keša”
CACHE_SUB=0
tool() {  # tool <id> <kb> <putanja> <naziv> <napomena>
  case "$3" in "$H/Library/Caches/"*) CACHE_SUB=$((CACHE_SUB + $2)) ;; esac
  reg "$1" 1 "$2" "$4" "$5"
}

if has brew; then
  status "Homebrew"; p=$(brew --cache 2>/dev/null)
  tool brew "$(size_kb "$p")" "$p" "Homebrew keš" "brew cleanup --prune=all (briše i stare verzije paketa)"
fi
status "npm"; p="$H/.npm/_cacache"
tool npm "$(size_kb "$p")" "$p" "npm keš" "npm cache clean --force"
if has pnpm; then
  status "pnpm"; p=$(pnpm store path 2>/dev/null)
  tool pnpm "$(size_kb "$p")" "$p" "pnpm store (najviše)" "pnpm store prune – briše samo pakete koje nijedan projekat ne koristi"
fi
status "Gradle"; p="$H/.gradle/caches"
tool gradle "$(size_kb "$p")" "$p" "Gradle keš" "ponovo se skida pri buildu; preskače se ako Gradle daemon radi"
status "Cargo"; p="$H/.cargo/registry/cache"
tool cargo "$(size_kb "$p")" "$p" "Cargo registry keš" "ponovo se skida pri buildu"

CONDA_BIN=""
for c in "${CONDA_EXE:-}" "$(command -v conda 2>/dev/null)" \
         "$H/miniconda3/bin/conda" "$H/anaconda3/bin/conda" "$H/miniforge3/bin/conda" \
         "$H/mambaforge/bin/conda" "$H/opt/miniconda3/bin/conda" "$H/opt/anaconda3/bin/conda"; do
  case "$c" in /*) if [ -f "$c" ] && [ -x "$c" ]; then CONDA_BIN=$c; break; fi ;; esac
done
if [ -n "$CONDA_BIN" ]; then
  status "Conda"; p="$(dirname "$(dirname "$CONDA_BIN")")/pkgs"
  tool conda "$(size_kb "$p")" "$p" "Conda paketi (najviše)" "conda clean --all – samo nekorišćeni paketi i arhive"
fi

ELECTRON="Slack|Slack/Cache
Slack|Slack/Code Cache
Slack|Slack/Service Worker/CacheStorage
Discord|discord/Cache
Discord|discord/Code Cache
Visual Studio Code|Code/Cache
Visual Studio Code|Code/CachedData
Visual Studio Code|Code/CachedExtensionVSIXs
Cursor|Cursor/Cache
Cursor|Cursor/CachedData"
status "Slack / Discord / VS Code"
kb=0
while IFS='|' read -r _ sub; do
  [ -n "$sub" ] && kb=$((kb + $(size_kb "$H/Library/Application Support/$sub")))
done <<EOF
$ELECTRON
EOF
reg electron 1 "$kb" "Keš Slack / Discord / VS Code / Cursor" "aplikacije ga ponovo naprave; upaljene se preskaču"

status "~/Library/Caches"
for k in $CACHE_KEEP; do CACHE_SUB=$((CACHE_SUB + $(size_kb "$H/Library/Caches/$k"))); done
reg caches 1 "$(( $(size_kb "$H/Library/Caches") - CACHE_SUB ))" "Keš aplikacija (~/Library/Caches)" \
  "aplikacije ga same ponovo naprave; keš upaljenih se preskače"

# ---------- jedan prolaz kroz home: node_modules, .turbo, fajlovi > 1 GB ----------

status "projekti i veliki fajlovi u home folderu (može potrajati)"
find "$H" -xdev \( -path "$H/Library" -o -path "$H/.Trash" -o -name '*.app' \
            -o -name '*.photoslibrary' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
  -o -type d \( -name node_modules -o -name .turbo \) -prune -print \
  -o -type f -size +1G -print 2>/dev/null > "$TMP/scan"

# projekat je „aktivan” ako je neki njegov fajl mijenjan u zadnjih NM_DAYS dana
proj_active() {
  [ -n "$(find "$1" -maxdepth 3 \( -name node_modules -o -name .git -o -name .turbo -o -name .next \) -prune \
          -o -type f ! -name .DS_Store -mtime -"$NM_DAYS" -print -quit 2>/dev/null)" ]
}
# relativna putanja projekta je u skrivenom folderu ili u ~/Applications?
off_limits() { case "$1" in .*|*/.*|Applications|Applications/*) return 0 ;; esac; return 1; }

: > "$TMP/nm"; : > "$TMP/turbo"; : > "$TMP/big"
NM_ACTIVE=0
while IFS= read -r p; do
  [ -n "$p" ] || continue
  if [ -d "$p" ] && [ ! -L "$p" ]; then
    case "$p" in
      */node_modules)
        proj=${p%/node_modules}
        [ "$proj" = "$H" ] && continue
        off_limits "${proj#"$H"/}" && continue
        [ -f "$proj/package.json" ] || continue
        status "node_modules: $(tilde "$proj")"
        if proj_active "$proj"; then NM_ACTIVE=$((NM_ACTIVE + 1)); else printf '%s\n' "$p" >> "$TMP/nm"; fi ;;
      */.turbo)
        proj=${p%/.turbo}
        [ "$proj" = "$H" ] && continue
        off_limits "${proj#"$H"/}" && continue
        [ -d "$p/cache" ] && printf '%s\n' "$p/cache" >> "$TMP/turbo" ;;
    esac
  elif [ -f "$p" ]; then
    printf '%s\n' "$p" >> "$TMP/big"
  fi
done < "$TMP/scan"

status "Turborepo keš"
reg turbo 1 "$(size_list_kb "$TMP/turbo")" "Turborepo keš (.turbo/cache)" "turbo ga ponovo napravi"

# ---------- 2) pregledaj prije brisanja ----------

status "Downloads instaleri"
find "$H/Downloads" -mindepth 1 -maxdepth 1 -type f \( -iname '*.dmg' -o -iname '*.pkg' \) -print 2>/dev/null > "$TMP/inst"
reg installers 2 "$(size_list_kb "$TMP/inst")" "Downloads: instaleri (.dmg/.pkg)" \
  "premještaju se u Kantu – možeš ih vratiti"

status "node_modules"
NM_COUNT=$(grep -c . "$TMP/nm" 2>/dev/null || true)
NM_NOTE="vraćaš ih sa npm/pnpm/yarn install"
[ "$NM_ACTIVE" -gt 0 ] && NM_NOTE="$NM_NOTE; $NM_ACTIVE aktivnih projekata se ne dira"
reg nodemods 2 "$(size_list_kb "$TMP/nm")" "node_modules ($NM_COUNT projekata nediranih ${NM_DAYS}+ dana)" "$NM_NOTE"

DOCKER_OK=0
if has docker; then
  status "Docker"
  if docker info >/dev/null 2>&1; then
    DOCKER_OK=1
    kb=$(docker system df --format '{{.Type}}|{{.Reclaimable}}' 2>/dev/null | awk -F'|' '
      $1=="Images" || $1=="Build Cache" {
        v=$2; sub(/ .*/, "", v); n=v+0; u=v; gsub(/[0-9.]/, "", u); m=0
        if (u=="B") m=0.001; else if (u=="kB"||u=="KB") m=1; else if (u=="MB") m=1000
        else if (u=="GB") m=1000000; else if (u=="TB") m=1000000000
        s+=n*m
      }
      END { printf "%d", s*1000/1024 }')
    reg docker 2 "${kb:-0}" "Docker: nekorišćeni image-i i build keš" \
      "kontejneri i volume-i OSTAJU; image-i se po potrebi ponovo skidaju"
  else
    note "Docker nije upaljen – upali Docker Desktop i pokreni skriptu ponovo za Docker dio."
  fi
fi

if [ -d "$H/.cache" ] && [ ! -L "$H/.cache" ]; then
  status "~/.cache"
  find "$H/.cache" -mindepth 1 -maxdepth 1 -exec du -sk {} + 2>/dev/null | sort -nr > "$TMP/dotcache"
  reg dotcache 2 "$(awk '{s+=$1} END{print s+0}' "$TMP/dotcache")" "~/.cache (modeli, alati…)" \
    "biraš podfoldere; npr. HuggingFace modeli se ponovo skidaju (dugo)"
fi

status "Xcode DeviceSupport"
reg devsupport 2 "$(size_kb "$H/Library/Developer/Xcode/iOS DeviceSupport" "$H/Library/Developer/Xcode/watchOS DeviceSupport")" \
  "Xcode DeviceSupport" "Xcode ga ponovo skine kad povežeš uređaj"

# simctl samo ako simulatori postoje (inače xcrun može da otvori instalaciju alata)
if [ -d "$H/Library/Developer/CoreSimulator/Devices" ] && has xcrun; then
  status "iOS simulatori"
  xcrun simctl list devices unavailable 2>/dev/null \
    | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' > "$TMP/sims"
  kb=0
  while IFS= read -r u; do kb=$((kb + $(size_kb "$H/Library/Developer/CoreSimulator/Devices/$u"))); done < "$TMP/sims"
  reg sims 2 "$kb" "Nedostupni iOS simulatori" "xcrun simctl delete unavailable – simulatori za iOS verzije koje više nemaš"
fi

if has go; then
  status "Go moduli"; p=$(go env GOMODCACHE 2>/dev/null); [ -n "$p" ] || p="$H/go/pkg/mod"
  reg gomod 2 "$(size_kb "$p")" "Go moduli" "go clean -modcache – ponovo se skidaju pri buildu"
fi

status "iOS update fajlovi"
reg iosupd 2 "$(size_kb "$H/Library/iTunes/iPhone Software Updates" "$H/Library/iTunes/iPad Software Updates")" \
  "Stari iOS/iPadOS update fajlovi" "Finder ih ponovo skine ako zatreba"

# ---------- 3) samo informativno ----------

status "stari fajlovi u Downloads"
manual "Downloads: starije od 90 dana" \
  "$(find "$H/Downloads" -mindepth 1 -maxdepth 1 -mtime +90 ! -iname '*.dmg' ! -iname '*.pkg' -exec du -sk {} + 2>/dev/null | awk '{s+=$1} END{print s+0}')" \
  "open ~/Downloads – sortiraj po datumu i pregledaj"
status "Xcode Archives"
manual "Xcode Archives" "$(size_kb "$H/Library/Developer/Xcode/Archives")" \
  "Xcode → Window → Organizer (čuvaj arhive verzija koje su objavljene)"
status "iPhone backupi"
manual "iPhone/iPad backupi" "$(size_kb "$H/Library/Application Support/MobileSync/Backup")" \
  "Finder → tvoj uređaj → Manage Backups"
status "Mail"
manual "Mail prilozi" "$(size_kb "$H/Library/Containers/com.apple.mail/Data/Library/Mail Downloads")" \
  "zatvori Mail pa obriši sadržaj foldera ručno"
status "Messages"
manual "Messages prilozi" "$(size_kb "$H/Library/Messages/Attachments")" \
  "Messages → Settings → Keep messages: 1 Year"

TMS=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple' || true)

clear_status

# =============================================================
#  IZVJEŠTAJ
# =============================================================

GROUP_SUM=0
print_group() {   # print_group <grupa> <naslov> <boja>
  local list idx sum=0
  GROUP_SUM=0
  list=$(group_rows "$1")
  [ -n "$list" ] || return 0
  echo
  echo "${B}${3}${2}${N}"
  for idx in $list; do
    printf '  %10s  %s\n' "$(human "${IT_KB[$idx]}")" "${IT_LBL[$idx]}"
    printf '  %10s  %s↳ %s%s\n' '' "$D" "${IT_NOTE[$idx]}" "$N"
    sum=$((sum + IT_KB[idx]))
  done
  printf '  %10s  %sukupno%s\n' "$(human "$sum")" "$B" "$N"
  GROUP_SUM=$sum
}

print_group 1 "✅ SIGURNO (keš, smeće, logovi – sve se ponovo napravi)" "$G"
SAFE=$GROUP_SUM
print_group 2 "🔍 PREGLEDAJ (pita se svaka stavka posebno)" "$Y"
REVIEW=$GROUP_SUM

if [ -s "$TMP/manual" ]; then
  echo
  echo "${B}${C}📋 RUČNO – skripta ovo nikad ne briše${N}"
  sort -nr "$TMP/manual" | while IFS="$TAB" read -r kb label hint; do
    printf '  %10s  %s\n' "$(human "$kb")" "$label"
    printf '  %10s  %s↳ %s%s\n' '' "$D" "$hint" "$N"
  done
fi

if [ -s "$TMP/big" ]; then
  echo
  echo "${B}${C}📦 Najveći fajlovi (>1 GB) van ~/Library – samo informativno${N}"
  tr '\n' '\0' < "$TMP/big" | xargs -0 du -sk 2>/dev/null | sort -nr | head -10 \
    | while IFS="$TAB" read -r kb path; do
        printf '  %10s  %s\n' "$(human "$kb")" "$(tilde "$path")"
      done
fi

if [ "${TMS:-0}" -gt 0 ]; then
  note "Time Machine lokalni snapshotovi: $TMS – macOS ih sam briše kad zatreba prostor."
fi
if [ -s "$TMP/notes" ]; then
  echo
  while IFS= read -r line; do echo "${D}ℹ $line${N}"; done < "$TMP/notes"
fi

echo
echo "${B}──────────────────────────────────────────────${N}"
printf '  Sigurno:            %s%s%s\n' "$G$B" "$(human "$SAFE")" "$N"
printf '  Uz pregled još:     %s%s%s\n' "$Y$B" "$(human "$REVIEW")" "$N"
printf '  Ukupan potencijal:  %s%s%s  (slobodno %s → do %s)\n' "$B" "$(human $((SAFE + REVIEW)))" "$N" \
  "$(human "$DISK_FREE")" "$(human $((DISK_FREE + SAFE + REVIEW)))"
echo "${B}──────────────────────────────────────────────${N}"

if [ "$MODE" = dry ]; then
  echo "${D}Ništa nije obrisano. Za čišćenje pokreni: $0 --clean${N}"
  echo
  exit 0
fi

# =============================================================
#  ČIŠĆENJE
# =============================================================

[ "$CNT" -gt 0 ] || { echo "Nema ničeg vrijednog čišćenja. 🎉"; emit RESULT 0 "$DISK_FREE" "$DISK_FREE" 0; exit 0; }
if [ ! -t 0 ] && [ "$YES" -ne 1 ]; then
  echo "Za čišćenje pokreni skriptu u Terminalu (ili dodaj --yes za samo sigurnu grupu)."
  exit 1
fi

# ---------- upaljene aplikacije ----------

RUN=$(running_apps)
if [ -n "$RUN" ] && [ "$ALL" -ne 1 ]; then
  echo
  echo "${Y}Upaljeno:${N} $RUN"
  echo "  Najbolje ih zatvori. Ako ostanu upaljene, njihov keš se preskače."
  if [ -t 0 ]; then
    while :; do
      printf '  Zatvori ih pa pritisni Enter (ili upiši s za nastavak svejedno): '
      a=""; IFS= read -r a || break
      case "$a" in s|S) break ;; esac
      RUN=$(running_apps)
      [ -z "$RUN" ] && { echo "  ${G}✓ Sve zatvoreno.${N}"; break; }
      echo "  Još radi: $RUN"
    done
  fi
fi

# ---------- izbor ----------

SAFE_LIST=$(group_rows 1)
if [ -n "$SAFE_LIST" ]; then
  choice=""
  if [ "$YES" -eq 1 ]; then
    choice=d
  else
    echo
    printf '%s' "${B}Očistiti ✅ SIGURNO ($(human "$SAFE"))?${N}  [d = sve · p = biram pojedinačno · Enter = preskoči] "
    IFS= read -r choice || choice=""
  fi
  case "$choice" in
    d|D|da|Da|DA|y|Y) for idx in $SAFE_LIST; do IT_SEL[$idx]=1; done ;;
    p|P) for idx in $SAFE_LIST; do
           ask "  $(human "${IT_KB[$idx]}")  ${IT_LBL[$idx]}? [d/N] " && IT_SEL[$idx]=1
         done ;;
  esac
fi

preview_list() {   # preview_list <fajl> <max> [ukloni_sufiks]
  local total p
  total=$(grep -c . "$1" 2>/dev/null || true)
  head -n "$2" "$1" | while IFS= read -r p; do
    printf '              %s· %s%s\n' "$D" "$(tilde "${p%"${3:-}"}")" "$N"
  done
  [ "$total" -gt "$2" ] && printf '              %s… i još %s%s\n' "$D" "$((total - $2))" "$N"
  return 0
}

pick_dotcache() {
  local idx=$1 i=0 a n kb p total
  awk -F'\t' '$1>10240' "$TMP/dotcache" > "$TMP/dc_list"
  : > "$TMP/dc_sel"
  [ -s "$TMP/dc_list" ] || { echo "              (nema podfoldera većih od 10 MB)"; return 0; }
  while IFS="$TAB" read -r kb p; do
    i=$((i + 1)); printf '      %3d) %10s  %s\n' "$i" "$(human "$kb")" "$(tilde "$p")"
  done < "$TMP/dc_list"
  total=$i
  printf '%s' "              Brojevi za brisanje (npr. 1 3), „sve” ili Enter za preskok: "
  a=""; IFS= read -r a || a=""
  case "$a" in
    "") return 0 ;;
    sve|Sve|SVE) cp "$TMP/dc_list" "$TMP/dc_sel" ;;
    *) set -f
       for n in $(printf '%s' "$a" | tr ',' ' '); do
         case "$n" in ''|*[!0-9]*) continue ;; esac
         [ "$n" -ge 1 ] && [ "$n" -le "$total" ] || continue
         sed -n "$((10#$n))p" "$TMP/dc_list" >> "$TMP/dc_sel"
       done
       set +f
       sort -u "$TMP/dc_sel" -o "$TMP/dc_sel" ;;
  esac
  [ -s "$TMP/dc_sel" ] || return 0
  IT_KB[$idx]=$(awk -F'\t' '{s+=$1} END{print s+0}' "$TMP/dc_sel")
  IT_SEL[$idx]=1
}

REVIEW_LIST=$(group_rows 2)
if [ -n "$REVIEW_LIST" ]; then
  if [ "$ALL" -eq 1 ]; then
    for idx in $REVIEW_LIST; do
      IT_SEL[idx]=1
      [ "${IT_ID[$idx]}" = dotcache ] && cp "$TMP/dotcache" "$TMP/dc_sel"
    done
  elif [ -t 0 ]; then
    echo
    echo "${B}${Y}🔍 Stavke za pregled – pitam za svaku:${N}"
    for idx in $REVIEW_LIST; do
      echo
      printf '  %s%10s  %s%s\n' "$B" "$(human "${IT_KB[$idx]}")" "${IT_LBL[$idx]}" "$N"
      printf '              %s%s%s\n' "$D" "${IT_NOTE[$idx]}" "$N"
      case "${IT_ID[$idx]}" in
        dotcache)   pick_dotcache "$idx"; continue ;;
        nodemods)   preview_list "$TMP/nm" 8 "/node_modules" ;;
        installers) preview_list "$TMP/inst" 8
                    ask "              Premjestiti u Kantu? [d/N] " && IT_SEL[$idx]=1
                    continue ;;
      esac
      ask "              Obrisati? [d/N] " && IT_SEL[$idx]=1
    done
  else
    echo "${D}Stavke iz PREGLEDAJ se preskaču – nema terminala za pitanja.${N}"
  fi
fi

TOTAL_SEL=0; ANY=0; i=0
while [ $i -lt $CNT ]; do
  if [ "${IT_SEL[$i]}" = 1 ]; then
    ANY=1; [ "${IT_ID[$i]}" = installers ] || TOTAL_SEL=$((TOTAL_SEL + IT_KB[i]))
  fi
  i=$((i + 1))
done
[ "$ANY" -eq 1 ] || { echo; echo "Ništa nije izabrano – ništa nije obrisano."; emit RESULT 0 "$DISK_FREE" "$DISK_FREE" 0; exit 0; }

if [ "$YES" -ne 1 ]; then
  echo
  ask "${B}Spremno: briše se ~$(human "$TOTAL_SEL"). Krećem? [d/N]${N} " \
    || { echo "Prekinuto – ništa nije obrisano."; exit 0; }
fi

# ---------- izvršavanje ----------

: > "$TMP/log"; : > "$TMP/details"

empty_caches() {
  local dir="$H/Library/Caches" skip p name n=0
  { [ -d "$dir" ] && [ ! -L "$dir" ]; } || return 0
  skip=$(cache_skip_names)
  while IFS= read -r -d '' p; do
    name=${p##*/}
    # iCloud / sistemski keš koji ne vrijedi dirati (resinhronizacija, preuzimanja u toku)
    cache_keep "$name" && continue
    if [ -n "$skip" ] && printf '%s\n' "$skip" | grep -Fxq -- "$name"; then n=$((n + 1)); continue; fi
    remove_path "$p"
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  [ "$n" -gt 0 ] && R_MSG="preskočeno $n foldera upaljenih aplikacija"
  return 0
}

clean_electron() {
  local app sub skipped=""
  while IFS='|' read -r app sub; do
    [ -n "$sub" ] || continue
    if app_running "$app"; then
      case ",$skipped," in *",$app,"*) ;; *) skipped="${skipped:+$skipped,}$app" ;; esac
      continue
    fi
    empty_dir "$H/Library/Application Support/$sub"
  done <<EOF
$ELECTRON
EOF
  [ -n "$skipped" ] && R_MSG="upaljeno, preskočeno: $skipped"
  return 0
}

clean_nodemods() {
  local p n=0
  while IFS= read -r p; do
    [ "${p##*/}" = node_modules ] || continue
    [ -L "$p" ] && continue
    [ -f "${p%/node_modules}/package.json" ] || continue
    remove_path "$p"; n=$((n + 1))
    printf 'obrisano: %s\n' "$p" >> "$TMP/details"
  done < "$TMP/nm"
  R_MSG="$n projekata"
}

clean_installers() {
  local f n=0 bad=0
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    if to_trash "$f"; then n=$((n + 1)); printf 'u Kanti: %s\n' "$f" >> "$TMP/details"
    else bad=$((bad + 1)); fi
  done < "$TMP/inst"
  R_MSG="$n premješteno u Kantu"
  [ "$bad" -gt 0 ] && R_MSG="$R_MSG, $bad nije uspjelo (Full Disk Access?)"
  return 0
}

run_item() {
  R_MSG=""
  case "$1" in
    trash)   empty_dir "$H/.Trash" ;;
    logs)    empty_dir "$H/Library/Logs" ;;
    caches)  empty_caches ;;
    derived) if app_running Xcode; then R_MSG="Xcode je upaljen"; return 1; fi
             empty_dir "$H/Library/Developer/Xcode/DerivedData" ;;
    brew)    brew cleanup --prune=all >/dev/null 2>&1 ;;
    npm)     if has npm; then npm cache clean --force >/dev/null 2>&1; else remove_path "$H/.npm/_cacache"; fi ;;
    pnpm)    pnpm store prune >/dev/null 2>&1 ;;
    gradle)  if pgrep -f GradleDaemon >/dev/null 2>&1; then R_MSG="Gradle daemon radi – ./gradlew --stop"; return 1; fi
             remove_path "$H/.gradle/caches" ;;
    cargo)   remove_path "$H/.cargo/registry/cache" ;;
    conda)   "$CONDA_BIN" clean --all -y >/dev/null 2>&1 ;;
    electron) clean_electron ;;
    turbo)   while IFS= read -r p; do
               case "$p" in */.turbo/cache) remove_path "$p" ;; esac
             done < "$TMP/turbo" ;;
    docker)  if [ "$DOCKER_OK" -ne 1 ] || ! docker info >/dev/null 2>&1; then R_MSG="Docker nije upaljen"; return 1; fi
             docker image prune -a -f >/dev/null 2>&1
             docker builder prune -a -f >/dev/null 2>&1 ;;
    nodemods) clean_nodemods ;;
    dotcache) while IFS="$TAB" read -r _ p; do
               case "$p" in "$H/.cache/"*) remove_path "$p"; printf 'obrisano: %s\n' "$p" >> "$TMP/details" ;; esac
             done < "$TMP/dc_sel" ;;
    devsupport) empty_dir "$H/Library/Developer/Xcode/iOS DeviceSupport"
                empty_dir "$H/Library/Developer/Xcode/watchOS DeviceSupport" ;;
    sims)    xcrun simctl delete unavailable >/dev/null 2>&1 ;;
    gomod)   go clean -modcache >/dev/null 2>&1 ;;
    iosupd)  empty_dir "$H/Library/iTunes/iPhone Software Updates"
             empty_dir "$H/Library/iTunes/iPad Software Updates" ;;
    installers) clean_installers ;;
  esac
  return 0
}

# Kanta prva, instaleri zadnji (da završe u Kanti, a ne da se odmah obrišu)
EXEC_ORDER="trash logs caches derived brew npm pnpm gradle cargo conda electron turbo
            docker nodemods dotcache devsupport sims gomod iosupd installers"

n=0; i=0
while [ $i -lt $CNT ]; do [ "${IT_SEL[$i]}" = 1 ] && n=$((n + 1)); i=$((i + 1)); done
emit PLAN "$TOTAL_SEL" "$n"

BEFORE=$(free_kb)
DONE_KB=0; MOVED=0
echo
for id in $EXEC_ORDER; do
  idx=$(idx_of "$id") || continue
  [ "${IT_SEL[$idx]}" = 1 ] || continue
  label=${IT_LBL[$idx]}
  [ -t 1 ] && printf '  %s…  %s%s' "$D" "$label" "$N"
  emit RUN "$label"
  if run_item "$id"; then
    [ -t 1 ] && printf '\r\033[K'
    if [ "$id" = installers ]; then
      MOVED=1; emit MOVED "${IT_KB[$idx]}"; emit OK 0 "$label"
    else
      DONE_KB=$((DONE_KB + IT_KB[idx])); emit OK "${IT_KB[$idx]}" "$label"
    fi
    printf '  %s✓%s %10s  %s%s\n' "$G" "$N" "$(human "${IT_KB[$idx]}")" "$label" "${R_MSG:+  $D($R_MSG)$N}"
    printf 'OK\t%s\t%s\t%s\n' "$(human "${IT_KB[$idx]}")" "$label" "$R_MSG" >> "$TMP/log"
  else
    [ -t 1 ] && printf '\r\033[K'
    printf '  %s⤼%s %10s  %s  %s(preskočeno: %s)%s\n' "$Y" "$N" "" "$label" "$D" "$R_MSG" "$N"
    printf 'SKIP\t-\t%s\t%s\n' "$label" "$R_MSG" >> "$TMP/log"
    emit SKIP "$label"
  fi
done

# ---------- log ----------

LOG=""
if mkdir -p "$H/Library/Logs/mac-cleaner" 2>/dev/null; then
  LOG="$H/Library/Logs/mac-cleaner/$(date +%Y-%m-%d_%H%M%S).log"
  { echo "mac-cleaner – $(date)"; echo; cat "$TMP/log"
    [ -s "$TMP/details" ] && { echo; cat "$TMP/details"; }
  } > "$LOG" 2>/dev/null || LOG=""
fi

# ---------- rezultat ----------

sleep 2
AFTER=$(free_kb)
FREED=$((AFTER - BEFORE)); [ "$FREED" -lt 0 ] && FREED=0
emit RESULT "$DONE_KB" "$BEFORE" "$AFTER" "$MOVED"

echo
echo "${B}──────────────────────────────────────────────${N}"
printf '  Očišćeno:        %s%s%s\n' "$G$B" "$(human "$DONE_KB")" "$N"
printf '  Slobodno prije:  %s\n' "$(human "$BEFORE")"
printf '  Slobodno sad:    %s%s%s\n' "$B" "$(human "$AFTER")" "$N"
echo "${B}──────────────────────────────────────────────${N}"
[ "$MOVED" -eq 1 ] && echo "${Y}Instaleri su u Kanti – isprazni je kad provjeriš da ti ne trebaju.${N}"
[ -n "$LOG" ] && echo "${D}Spisak urađenog: $(tilde "$LOG")${N}"
if [ "$FREED" -lt $((DONE_KB / 2)) ]; then
  echo "${D}Slobodan prostor se ponekad ne vidi odmah: Time Machine lokalni snapshotovi neko vrijeme"
  echo "drže obrisano i macOS ih sam čisti. Ručno: tmutil thinlocalsnapshots / 999999999999 4${N}"
fi
echo
