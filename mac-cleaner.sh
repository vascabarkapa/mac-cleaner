#!/bin/bash
# =============================================================
#  mac-cleaner.sh – review and safely free up disk space on a Mac
#
#  Usage:
#    ./mac-cleaner.sh                 preview (DRY RUN) – nothing is deleted
#    ./mac-cleaner.sh --clean         preview, then clean with confirmation
#    ./mac-cleaner.sh --clean --yes   safe group without asking; items under
#                                     "review" are always asked one by one
#    ./mac-cleaner.sh --all           cleans everything except your own files,
#                                     without asking (installers go to the Trash)
#    ./mac-cleaner.sh --app           used by the app: lists the items, then
#                                     waits on stdin for what to delete
#    --days N                         node_modules only from projects you have
#                                     not touched for N+ days (default 30)
#
#  Safety:
#    • works only inside your home folder and refuses to run as root (sudo)
#    • NEVER touches: Photos, Music, Mail, Messages, iPhone backups,
#      Xcode Archives, Docker containers and volumes
#    • your own files (old downloads, screenshots, large files, data of deleted
#      apps, installers) are only offered, and only moved to the Trash
#    • skips the caches of apps that are running
#    • only removes node_modules from real projects (next to a package.json),
#      not from hidden folders, applications or VS Code extensions
#    • a list of what was deleted goes to ~/Library/Logs/mac-cleaner/
#
#  Tip: give Terminal Full Disk Access (System Settings → Privacy &
#  Security → Full Disk Access) so it can see the Trash, Mail and Messages.
# =============================================================

set -u
umask 077
export LC_NUMERIC=C

TAB=$'\t'
fail() { printf '%s\n' "$*" >&2; exit 1; }

# ---------- options ----------

MODE=dry; YES=0; ALL=0; APP=0; NM_DAYS=30
while [ $# -gt 0 ]; do
  case "$1" in
    --clean)  MODE=clean ;;
    --yes|-y) YES=1 ;;
    --all)    MODE=clean; YES=1; ALL=1 ;;
    --app)    MODE=clean; YES=1; APP=1 ;;
    --days)   NM_DAYS="${2:-}"; [ $# -gt 1 ] && shift ;;
    -h|--help)
      awk 'NR>2 && /^#/ { if ($0 ~ /=====/) exit; sub(/^# ?/, ""); print; next } NR>2 { exit }' "$0"
      exit 0 ;;
    *) fail "Unknown option: $1   (help: $0 --help)" ;;
  esac
  shift
done

case "$NM_DAYS" in ''|*[!0-9]*) fail "--days needs a number of days, e.g. --days 60" ;; esac

# ---------- checks before anything else ----------

[ "$(uname -s)" = Darwin ] || fail "This script only runs on macOS."
[ "$(id -u)" -ne 0 ]       || fail "Do not run this with sudo – it does not need root, and it is safer without it."

H="${HOME%/}"
case "$H" in
  ''|/|/var/root|/private/var/root|/System|/System/*) fail "HOME ($HOME) is not valid, aborting." ;;
esac
{ [ -d "$H" ] && [ -O "$H" ]; } || fail "HOME ($H) does not exist or is not yours, aborting."

# when launched from the app (Finder), PATH is shortened – add the usual tool locations
NVM_BIN=$(ls -d "$H"/.nvm/versions/node/*/bin 2>/dev/null | tail -1)
for d in /opt/homebrew/bin /opt/homebrew/sbin /usr/local/bin "$H/.cargo/bin" "$H/go/bin" /usr/local/go/bin \
         "$H/Library/pnpm" "$H/.volta/bin" "$NVM_BIN" /Applications/Docker.app/Contents/Resources/bin; do
  [ -n "$d" ] && [ -d "$d" ] || continue
  case ":$PATH:" in *":$d:"*) ;; *) PATH="$PATH:$d" ;; esac
done
export PATH

TMP=$(mktemp -d "${TMPDIR:-/tmp}/mac-cleaner.XXXXXX") || fail "Cannot create a temporary folder."
trap 'rm -rf "$TMP"' EXIT
trap 'kill $(jobs -p) 2>/dev/null; printf "\n%s\n" "Interrupted." >&2; exit 130' INT TERM

# the app sends its selection on stdin; keep it on fd 3 so that no tool can swallow it
if [ "$APP" -eq 1 ]; then exec 3<&0 </dev/null; fi
cd "$H" || fail "Cannot open $H."

if [ -t 1 ]; then
  B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; D=$'\033[2m'; N=$'\033[0m'
else
  B=; G=; Y=; C=; D=; N=
fi

# ---------- helper functions ----------

human() { awk -v k="${1:-0}" 'BEGIN{if(k<0)k=0;split("KB MB GB TB",u," ");i=1;while(k>=1024&&i<4){k/=1024;i++};printf "%.1f %s",k,u[i]}'; }
free_kb() { df -k / | awk 'NR==2{print $4}'; }
plural() { if [ "$1" -eq 1 ]; then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi; }
has() { command -v "$1" >/dev/null 2>&1; }
tilde() { case "$1" in "$H"/*) printf '~/%s' "${1#"$H"/}" ;; *) printf '%s' "$1" ;; esac; }

# tab-separated lines for the app (only with --app)
emit() { [ "$APP" -eq 1 ] || return 0; local IFS=$TAB; printf '@%s\n' "$*"; }

status()       { emit STATUS "$1"; [ -t 2 ] && printf '\r\033[K%s→ measuring: %s%s' "$D" "$1" "$N" >&2; return 0; }
clear_status() { [ -t 2 ] && printf '\r\033[K' >&2; return 0; }

# total size (KB) of all existing paths
size_kb() {
  local p s t=0
  for p in "$@"; do
    [ -n "$p" ] && [ -e "$p" ] || continue
    s=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
    t=$((t + ${s:-0}))
  done
  echo "$t"
}

# "kb<TAB>path" for every path listed in a file (one per line), measured by up to 4 jobs
du_list() {
  local n i=0 pids=""
  n=$(grep -c . "$1" 2>/dev/null) || return 0
  [ "$n" -gt 4 ] && n=4
  while [ $i -lt "$n" ]; do
    awk -v n="$n" -v i="$i" 'NR % n == i' "$1" | tr '\n' '\0' | xargs -0 du -sk > "$1.du$i" 2>/dev/null &
    pids="$pids $!"; i=$((i + 1))
  done
  wait $pids
  cat "$1".du[0-3] 2>/dev/null; rm -f "$1".du[0-3]
}
sum_kb() { awk '{s+=$1} END{print s+0}' "$@"; }
size_list_kb() { du_list "$1" | sum_kb; }

# path must be inside $HOME, with no ".." tricks
in_home() {
  case "$1" in "$H"/?*) ;; *) return 1 ;; esac
  case "$1" in */../*|*/..|*/./*) return 1 ;; esac
  return 0
}

# delete the CONTENTS of a folder (the folder itself stays)
empty_dir() {
  in_home "$1" || return 0
  { [ -d "$1" ] && [ ! -L "$1" ]; } || return 0
  find "$1" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null
  return 0
}

# delete a folder/file
remove_path() {
  in_home "$1" || return 0
  { [ -e "$1" ] || [ -L "$1" ]; } || return 0
  rm -rf "$1" 2>/dev/null
  return 0
}

# move a file to the Trash (can be restored)
to_trash() {
  local f=$1 base stem ext dest n
  in_home "$f" || return 1
  if has trash && trash "$f" >/dev/null 2>&1 && [ ! -e "$f" ]; then return 0; fi
  base=${f##*/}; stem=$base; ext=""; n=2
  case "$base" in ?*.*) stem=${base%.*}; ext=".${base##*.}" ;; esac
  dest="$H/.Trash/$base"
  while [ -e "$dest" ] || [ -L "$dest" ]; do dest="$H/.Trash/$stem $n$ext"; n=$((n + 1)); done
  mv -n "$f" "$dest" 2>/dev/null && [ ! -e "$f" ]
}

ask() {   # ask "question" → 0 if the answer is yes
  local a=""
  printf '%s' "$1"
  [ -t 0 ] && { IFS= read -r a || a=""; }
  case "$a" in y|Y|yes|Yes|YES) return 0 ;; esac
  return 1
}

# ---------- running apps ----------

WATCH_APPS="Safari,Google Chrome,Firefox,Arc,Brave Browser,Microsoft Edge,Opera,Vivaldi,Slack,Discord,Microsoft Teams,Notion,Spotify,Visual Studio Code,Cursor,Xcode,Android Studio"
app_running() { pgrep -f "/$1\\.app/Contents/MacOS/" >/dev/null 2>&1; }
running_apps() {
  local IFS=',' a out=""
  for a in $WATCH_APPS; do app_running "$a" && out="${out:+$out, }$a"; done
  printf '%s' "$out"
}

# bundle ids of running apps; their folders in ~/Library/Caches carry the same name
cache_skip_names() {
  has lsappinfo || return 0
  lsappinfo list 2>/dev/null | sed -n 's/.*bundleID="\([^"]*\)".*/\1/p' | sort -u
}

# caches in ~/Library/Caches that are never touched (iCloud, downloads in progress)
CACHE_KEEP="CloudKit com.apple.bird com.apple.cloudd com.apple.nsurlsessiond com.apple.iCloudHelper"
cache_keep() { case " $CACHE_KEEP " in *" $1 "*) return 0 ;; esac; return 1; }

# ---------- item list ----------
# group 1 = safe, group 2 = optional, group 3 = the user's own files (only moved to the Trash)

CNT=0
reg() {   # reg <id> <group> <kb> <label> <note>
  [ "${3:-0}" -gt 1024 ] 2>/dev/null || return 1   # ignore < 1 MB
  IT_ID[$CNT]=$1; IT_GRP[$CNT]=$2; IT_KB[$CNT]=$3; IT_LBL[$CNT]=$4; IT_NOTE[$CNT]=$5; IT_SEL[$CNT]=0
  emit ITEM "$1" "$2" "$3" "$4" "$5"
  CNT=$((CNT + 1))
  return 0
}
look() {   # look <id> <kb> <label> <hint> <path>   the user has to decide; the script never deletes this
  [ "${2:-0}" -gt 51200 ] 2>/dev/null || return 0   # ignore < 50 MB
  printf '%s\t%s\t%s\n' "$2" "$3" "$4" >> "$TMP/manual"
  emit LOOK "$1" "$2" "$3" "$4" "$5"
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
#  MEASURING
# =============================================================

: > "$TMP/manual"; : > "$TMP/notes"

echo
if [ "$MODE" = dry ]; then
  echo "${B}🧹 Mac cleaner${N}  ${D}preview – nothing is deleted${N}"
else
  echo "${B}🧹 Mac cleaner${N}  ${D}cleaning – asks before everything${N}"
fi
read -r DISK_TOTAL DISK_FREE < <(df -k / | awk 'NR==2{print $2, $4}')
echo "Disk: $(human "$DISK_TOTAL"), free: ${B}$(human "$DISK_FREE")${N}"

NO_FDA=0
for p in "$H/.Trash" "$H/Library/Messages" "$H/Library/Mail"; do
  if [ -d "$p" ] && ! ls "$p" >/dev/null 2>&1; then NO_FDA=1; fi
done
if [ "$NO_FDA" -eq 1 ]; then
  echo "${Y}⚠ No Full Disk Access – the Trash and caches of App Store apps are left out.${N}"
  emit WARN fda
fi

# ---------- what each item covers ----------
# cur_kb is used twice: for the scan, and after cleaning to see what was really freed

# name | app | folders in ~/Library/Caches (;) | profiles in ~/Library/Application Support
BROWSERS="Safari|Safari|com.apple.Safari|
Google Chrome|Google Chrome|Google/Chrome|Google/Chrome
Firefox|Firefox|Firefox;org.mozilla.firefox|
Microsoft Edge|Microsoft Edge|Microsoft Edge|Microsoft Edge
Brave|Brave Browser|BraveSoftware|BraveSoftware/Brave-Browser
Arc|Arc|Arc;company.thebrowser.Browser|Arc/User Data
Opera|Opera|com.operasoftware.Opera|com.operasoftware.Opera
Vivaldi|Vivaldi|Vivaldi|Vivaldi"

# files that this user has open in ~/Library: shows that an app is running, whatever its name is
list_open() {
  lsof -nPw -u "$(id -u)" -Fn 2>/dev/null | sed -n 's/^n//p' | grep -F "$H/Library/" > "$TMP/open.new"
  mv "$TMP/open.new" "$TMP/open"
}
in_use() { DIR="$1/" awk 'index($0, ENVIRON["DIR"]) == 1 { f = 1; exit } END { exit !f }' "$TMP/open"; }

app_dir() { if [ -d "$4" ] && [ ! -L "$4" ]; then printf '%s\t%s\t%s\t%s\n' "$@"; fi; }
chromium_dirs() {   # chromium_dirs <item> <name> <busy> <profile folder>
  local sub
  for sub in "Code Cache" GPUCache DawnCache DawnGraphiteCache DawnWebGPUCache "Service Worker/CacheStorage"; do
    app_dir "$1" "$2" "$3" "$4/$sub"
  done
}
# "<item><TAB><name><TAB><busy 0|1><TAB><folder>" for every cache folder of browsers and of
# desktop apps built on Chromium (Slack, Discord, Teams, Notion, VS Code …)
app_dirs() {
  local as="$H/Library/Application Support" name app caches profiles busy d
  while IFS='|' read -r name app caches profiles; do
    busy=0; app_running "$app" && busy=1
    while IFS= read -r d; do app_dir browsers "$name" "$busy" "$H/Library/Caches/$d"; done < <(printf '%s\n' "$caches" | tr ';' '\n')
    [ "$name" = Safari ] && [ "$NO_FDA" -eq 0 ] \
      && app_dir browsers Safari "$busy" "$H/Library/Containers/com.apple.Safari/Data/Library/Caches"
    [ -n "$profiles" ] || continue
    chromium_dirs browsers "$name" "$busy" "$as/$profiles"
    for d in "$as/$profiles"/*/; do chromium_dirs browsers "$name" "$busy" "${d%/}"; done
  done <<EOF
$BROWSERS
EOF
  busy=0; app_running "Android Studio" && busy=1
  for d in "$H/Library/Caches/Google/AndroidStudio"*; do app_dir desktop "Android Studio" "$busy" "$d"; done
  for d in "$as"/* "$as/Microsoft/Teams"; do
    { [ -d "$d" ] && [ ! -L "$d" ]; } || continue
    { [ -d "$d/Code Cache" ] || [ -d "$d/GPUCache" ]; } || continue
    name=${d#"$as/"}
    case "$name" in
      com.operasoftware.*) continue ;;
      Code)            name="Visual Studio Code" ;;
      discord)         name=Discord ;;
      Microsoft/Teams) name="Microsoft Teams" ;;
    esac
    busy=0; { app_running "$name" || in_use "$d"; } && busy=1
    desktop_dirs "$name" "$busy" "$d"
    for app in "$d"/Partitions/*/; do desktop_dirs "$name" "$busy" "${app%/}"; done
  done
}
desktop_dirs() {   # desktop_dirs <name> <busy> <folder>
  chromium_dirs desktop "$1" "$2" "$3"
  app_dir desktop "$1" "$2" "$3/CachedData"
  app_dir desktop "$1" "$2" "$3/CachedExtensionVSIXs"
  # "Cache" only if it is Chromium's web cache and not something the app keeps there
  if [ -d "$3/Cache/Cache_Data" ]; then app_dir desktop "$1" "$2" "$3/Cache/Cache_Data"
  elif [ -f "$3/Cache/index" ]; then app_dir desktop "$1" "$2" "$3/Cache"; fi
}
# writes browsers.kb and desktop.kb ("kb<TAB>name"), apps.busy_kb and apps.busy_names
app_sizes() {
  local id
  app_dirs > "$TMP/appdirs"
  cut -f4 "$TMP/appdirs" > "$TMP/appdirs.paths"
  du_list "$TMP/appdirs.paths" > "$TMP/appdirs.kb"
  awk -F'\t' -v OFS='\t' 'FNR==NR { kb[$2]=$1; next } { k=$1 OFS $2 OFS $3; s[k]+=kb[$4] } END { for (k in s) print s[k], k }' \
    "$TMP/appdirs.kb" "$TMP/appdirs" > "$TMP/appsizes"
  for id in browsers desktop; do
    awk -F'\t' -v OFS='\t' -v id="$id" -v scope="$SCOPE" '$2==id && $1>1024 && (scope=="all" || $4==0) { print $1, $3 }' "$TMP/appsizes" > "$TMP/$id.kb"
  done
  awk -F'\t' '$4==1 { s+=$1 } END { print s+0 }' "$TMP/appsizes" > "$TMP/apps.busy_kb"
  awk -F'\t' '$4==1 && $1>10240' "$TMP/appsizes" | sort -nr | cut -f3 > "$TMP/apps.busy_names"
}
# current size of the chosen apps of one item
chosen_apps_kb() {
  cut -f2 "$TMP/$1.kb" > "$TMP/$1.names"
  app_dirs | awk -F'\t' -v id="$1" 'FNR==NR { want[$0]=1; next } $1==id && ($2 in want) { print $4 }' "$TMP/$1.names" - > "$TMP/$1.dirs"
  size_list_kb "$TMP/$1.dirs"
}

ADOBE="$H/Library/Application Support/Adobe/Common"
SPOTIFY="$H/Library/Application Support/Spotify/PersistentCache"

# folders covered by "App caches", NUL-separated: ~/Library/Caches and, with Full Disk Access,
# the caches of sandboxed apps. Left out: system caches (CACHE_KEEP) and everything that has its
# own item, such as Homebrew and the browsers.
cache_dirs() {   # cache_dirs <all|free|busy>
  local dir="$H/Library/Caches" nl=$'\n' tools="" busy="" p name is_busy
  { [ -d "$dir" ] && [ ! -L "$dir" ]; } || return 0
  tools="$nl$(cat "$TMP/toolcaches" 2>/dev/null)$nl"
  [ "$1" = all ] || busy="$nl$(cache_skip_names)$nl"
  while IFS= read -r -d '' p; do
    name=${p##*/}
    cache_keep "$name" && continue
    case "$tools" in *"$nl$name$nl"*) continue ;; esac
    is_busy=0
    case "$busy" in *"$nl$name$nl"*) is_busy=1 ;; esac
    case "$1$is_busy" in free1|busy0) continue ;; esac
    printf '%s\0' "$p"
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

  [ "$NO_FDA" -eq 0 ] || return 0   # macOS would ask for permission for every single app
  for dir in "$H/Library/Containers"/*/Data/Library/Caches; do
    { [ -d "$dir" ] && [ ! -L "$dir" ]; } || continue
    name=${dir#"$H/Library/Containers/"}; name=${name%%/*}
    case "$name" in com.apple.mediaanalysisd) ;; com.apple.*) continue ;; esac
    if [ "$1" != all ]; then
      is_busy=0
      case "$busy" in *"$nl$name$nl"*) is_busy=1 ;; *) in_use "${dir%/Data/*}" && is_busy=1 ;; esac
      case "$1$is_busy" in free1|busy0) continue ;; esac
    fi
    find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null
  done
}
caches_kb() { cache_dirs "$1" | xargs -0 du -sk 2>/dev/null | sum_kb; }

docker_kb() {
  docker system df --format '{{.Type}}|{{.Reclaimable}}' 2>/dev/null | awk -F'|' '
    $1=="Images" || $1=="Build Cache" {
      v=$2; sub(/ .*/, "", v); n=v+0; u=v; gsub(/[0-9.]/, "", u); m=0
      if (u=="B") m=0.001; else if (u=="kB"||u=="KB") m=1; else if (u=="MB") m=1000
      else if (u=="GB") m=1000000; else if (u=="TB") m=1000000000
      s+=n*m
    }
    END { printf "%d", s*1000/1024 }'
}

CONDA_BIN=""
for c in "${CONDA_EXE:-}" "$(command -v conda 2>/dev/null)" \
         "$H/miniconda3/bin/conda" "$H/anaconda3/bin/conda" "$H/miniforge3/bin/conda" \
         "$H/mambaforge/bin/conda" "$H/opt/miniconda3/bin/conda" "$H/opt/anaconda3/bin/conda"; do
  case "$c" in /*) if [ -f "$c" ] && [ -x "$c" ]; then CONDA_BIN=$c; break; fi ;; esac
done

TOOLS="brew npm pnpm gradle cargo conda gomod"
tool_path() {
  local p
  case "$1" in
    brew)   has brew && brew --cache 2>/dev/null ;;
    npm)    echo "$H/.npm/_cacache" ;;
    pnpm)   has pnpm && pnpm store path 2>/dev/null ;;
    gradle) echo "$H/.gradle/caches" ;;
    cargo)  echo "$H/.cargo/registry/cache" ;;
    conda)  [ -n "$CONDA_BIN" ] && echo "$(dirname "$(dirname "$CONDA_BIN")")/pkgs" ;;
    gomod)  has go && { p=$(go env GOMODCACHE 2>/dev/null); echo "${p:-$H/go/pkg/mod}"; } ;;
  esac
}

SCOPE=all; [ "$APP" -eq 1 ] && SCOPE=free   # the app never counts what it would skip
cur_kb() {   # cur_kb <id> → current size in KB
  case "$1" in
    trash)      size_kb "$H/.Trash" ;;
    logs)       size_kb "$H/Library/Logs" ;;
    derived)    size_kb "$H/Library/Developer/Xcode/DerivedData" ;;
    brew|npm|pnpm|gradle|cargo|conda|gomod) size_kb "$(cat "$TMP/path.$1" 2>/dev/null)" ;;
    browsers|desktop) chosen_apps_kb "$1" ;;
    adobe)      size_kb "$ADOBE/Media Cache Files" "$ADOBE/Media Cache" "$ADOBE/Peak Files" ;;
    spotify)    size_kb "$SPOTIFY" ;;
    caches)     caches_kb "$SCOPE" ;;
    turbo)      size_list_kb "$TMP/turbo" ;;
    nodemods)   size_list_kb "$TMP/nm" ;;
    docker)     docker info >/dev/null 2>&1 && : > "$TMP/docker_ok" && docker_kb ;;
    dotcache)   cut -f2 "$TMP/dotcache.kb" > "$TMP/dc_paths"; size_list_kb "$TMP/dc_paths" ;;
    devsupport) size_kb "$H/Library/Developer/Xcode/iOS DeviceSupport" "$H/Library/Developer/Xcode/watchOS DeviceSupport" ;;
    sims)       sed "s|^|$H/Library/Developer/CoreSimulator/Devices/|" "$TMP/sims" > "$TMP/sim_paths"; size_list_kb "$TMP/sim_paths" ;;
    iosupd)     size_kb "$H/Library/iTunes/iPhone Software Updates" "$H/Library/iTunes/iPad Software Updates" ;;
  esac
}

# ---------- the user's own files: found by age and size, never deleted, only moved to the Trash ----------

OLD=$(/bin/date -v-180d +%s)
last_used() {   # last time a file or app was opened, as a Unix time; 0 if macOS does not know
  /bin/date -j -f '%Y-%m-%d %H:%M:%S %z' "$(mdls -raw -name "${2:-kMDItemLastUsedDate}" "$1" 2>/dev/null)" +%s 2>/dev/null || echo 0
}
# added_before <days> <file with paths>   prints the paths that were put in their folder before that.
# The modification date is not enough: a file unpacked or copied yesterday can keep a date from years ago.
added_before() {
  tr '\n' '\0' < "$2" | xargs -0 mdls -name kMDItemDateAdded 2>/dev/null | sed 's/^[^=]*= //' > "$2.added"
  [ "$(grep -c '' "$2.added")" -eq "$(grep -c '' "$2")" ] || : > "$2.added"   # one line per path, or none at all
  tr '\n' '\0' < "$2" | xargs -0 /usr/bin/stat -f '%c%t%N' > "$2.changed" 2>/dev/null
  awk -F'\t' -v day="$(/bin/date -u -v-"$1"d '+%Y-%m-%d')" -v sec="$(/bin/date -v-"$1"d +%s)" '
    f==1 { added[FNR]=$0; next }
    f==2 { t=$1; sub(/^[^\t]*\t/, ""); changed[$0]=t; next }
    added[FNR] ~ /^[0-9]/ { if (substr(added[FNR],1,10) < day) print; next }
    ($0 in changed) && changed[$0]+0 < sec+0' f=1 "$2.added" f=2 "$2.changed" f=3 "$2"
}
has_recent() { [ -n "$(find "$1" -type f ! -name .DS_Store -mtime -"$2" -print -quit 2>/dev/null)" ]; }

list_installers() {
  find "$H/Downloads" -mindepth 1 -maxdepth 1 -type f \( -iname '*.dmg' -o -iname '*.pkg' \) -print 2>/dev/null
}
list_downloads() {
  find "$H/Downloads" -mindepth 1 -maxdepth 1 ! -name '.*' ! -iname '*.dmg' ! -iname '*.pkg' -mtime +90 -print 2>/dev/null \
    | while IFS= read -r p; do
        [ -d "$p" ] && has_recent "$p" 90 && continue
        printf '%s\n' "$p"
      done > "$TMP/downloads.old"
  added_before 90 "$TMP/downloads.old"
}
# macOS marks every screenshot and screen recording, so the file name does not matter
list_screenshots() {
  local dir
  dir=$(defaults read com.apple.screencapture location 2>/dev/null); dir=${dir%/}
  case "$dir" in "~/"*) dir="$H/${dir#"~/"}" ;; esac
  in_home "$dir" && [ -d "$dir" ] || dir="$H/Desktop"
  printf '%s\n' "$H/Desktop" "$dir" | sort -u | while IFS= read -r dir; do
    /usr/bin/find "$dir" -mindepth 1 -maxdepth 1 -type f -mtime +30 -xattrname com.apple.metadata:kMDItemIsScreenCapture -print 2>/dev/null
  done
}
# folders named after an app (com.vendor.app) when no app of that vendor is installed any more
list_leftovers() {
  local p id a
  { mdfind -0 'kMDItemContentType == "com.apple.application-bundle"' 2>/dev/null | xargs -0 mdls -name kMDItemCFBundleIdentifier 2>/dev/null \
      | sed -n 's/.*= "\(.*\)"$/\1/p'
    for a in /Applications/*.app /Applications/*/*.app "$H"/Applications/*.app; do
      [ -e "$a" ] && /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$a/Contents/Info.plist" 2>/dev/null
    done
  } | tr '[:upper:]' '[:lower:]' | sort -u > "$TMP/app_ids"
  [ "$(grep -c . "$TMP/app_ids")" -ge 20 ] || return 0   # Spotlight is off: better to offer nothing
  cut -d. -f1,2 "$TMP/app_ids" | sort -u > "$TMP/vendors"
  find "$H/Library/Application Support" "$H/Library/WebKit" "$H/Library/HTTPStorages" -mindepth 1 -maxdepth 1 -type d -name '*.*.*' -print 2>/dev/null \
    | while IFS= read -r p; do
        id=$(printf '%s' "${p##*/}" | tr '[:upper:]' '[:lower:]')
        printf '%s\n' "$id" | grep -Eq '^[a-z]{2,6}\.[a-z0-9-]+\.[a-z0-9._-]+$' || continue
        case "$id" in com.apple.*) continue ;; esac
        printf '%s\n' "$id" | cut -d. -f1,2 | grep -Fxq -f - "$TMP/vendors" && continue
        has_recent "$p" 90 && continue
        printf '%s\n' "$p"
      done
}
# 500 MB or more, not changed or opened for 6 months. Left out: Downloads (own item), Pictures,
# Music, hidden folders, and files inside packages such as virtual machines and video projects.
old_big_file() {
  local rel=${1#"$H"/}
  off_limits "$rel" && return 1
  case "$rel" in Downloads/*|Pictures/*|Music/*|Library/*) return 1 ;; esac
  case "$rel" in *.pvm/*|*.vmwarevm/*|*.utm/*|*.sparsebundle/*|*.fcpbundle/*|*.imovielibrary/*|*.aplibrary/*|*.lrdata/*|*.logicx/*|*.band/*|*.theater/*) return 1 ;; esac
  [ "$(/usr/bin/stat -f %m "$1")" -lt "$OLD" ] && [ "$(last_used "$1")" -lt "$OLD" ]
}
list_unused_apps() {
  local a t
  for a in /Applications/*.app; do
    { [ -d "$a" ] && [ ! -L "$a" ]; } || continue
    case "$a" in "/Applications/Install macOS"*) continue ;; esac
    t=$(last_used "$a"); [ "$t" -gt 0 ] || t=$(last_used "$a" kMDItemDateAdded)
    [ "$t" -gt 0 ] && [ "$t" -lt "$OLD" ] && printf '%s\n' "$a"
  done
}

# ---------- start all measurements at once ----------

# list_job <id> <min kb>   measures what list_<id> prints, in the background → "$TMP/<id>.kb"
list_job() {
  ( "list_$1" > "$TMP/$1.list"; du_list "$TMP/$1.list" | awk -F'\t' -v min="$2" '$1>min' > "$TMP/$1.kb" ) & eval "PID_$1=$!"
}
start() { ( cur_kb "$1" > "$TMP/kb.$1" ) & eval "PID_$1=$!"; }
take() {   # take <id> <group> <label> <note>   waits for the job and lists the item
  status "$3"
  eval "wait \$PID_$1" 2>/dev/null
  reg "$1" "$2" "$(cat "$TMP/kb.$1" 2>/dev/null)" "$3" "$4"
}

# one pass over home: node_modules, .turbo and files > 500 MB
: > "$TMP/scan"
if [ "$APP" -eq 1 ]; then
  find "$H" -xdev \( -path "$H/Library" -o -path "$H/Applications" -o -name '*.app' \
              -o -name '*.photoslibrary' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
    -o -type d \( -name node_modules -o -name .turbo \) -prune -print \
    -o -type d -name '.*' -prune \
    -o -type f -size +500M -print 2>/dev/null > "$TMP/scan" &
else
  find "$H" -xdev \( -path "$H/Library" -o -path "$H/.Trash" -o -name '*.app' \
              -o -name '*.photoslibrary' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
    -o -type d \( -name node_modules -o -name .turbo \) -prune -print \
    -o -type f -size +500M -print 2>/dev/null > "$TMP/scan" &
fi
PID_scan=$!

: > "$TMP/dotcache"; : > "$TMP/sims"
if [ -d "$H/.cache" ] && [ ! -L "$H/.cache" ]; then
  find "$H/.cache" -mindepth 1 -maxdepth 1 -exec du -sk {} + 2>/dev/null | sort -nr > "$TMP/dotcache" &
fi
PID_dotcache=$!

status "installed tools"
( list_open ) & pids=$!
for id in $TOOLS; do ( tool_path "$id" > "$TMP/path.$id" ) & pids="$pids $!"; done
wait $pids
{ printf '%s\n' "$BROWSERS" | cut -d'|' -f3 | tr ';' '\n' | cut -d/ -f1
for id in $TOOLS; do   # what has its own item is not part of "App caches"
  p=$(cat "$TMP/path.$id")
  case "$p" in "$H/Library/Caches/"?*) p=${p#"$H/Library/Caches/"}; printf '%s\n' "${p%%/*}" ;; esac
done; } > "$TMP/toolcaches"

HAS_SIMS=0
# simctl only if simulators exist (otherwise xcrun may open the tools installer)
if [ -d "$H/Library/Developer/CoreSimulator/Devices" ] && has xcrun; then
  HAS_SIMS=1
  xcrun simctl list devices unavailable 2>/dev/null \
    | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' > "$TMP/sims"
fi

for id in trash logs derived $TOOLS adobe spotify caches devsupport iosupd; do start "$id"; done
( app_sizes ) & PID_apps=$!
list_job installers 0
list_job downloads 1024
list_job screenshots 0
list_job leftovers 1024
list_job unused_apps 0
[ "$HAS_SIMS" -eq 1 ] && start sims
has docker && start docker
if [ "$APP" -eq 1 ]; then
  ( caches_kb busy > "$TMP/kb.busy" ) & PID_busy=$!
fi

# items with a list to choose from keep it as "kb<TAB>path or name" in $TMP/<id>.kb
subs() {   # subs <id>   sends the list to the app, biggest first
  local kb p
  [ "$APP" -eq 1 ] || return 0
  sort -nr "$TMP/$1.kb" | while IFS="$TAB" read -r kb p; do emit SUB "$1" "$kb" "$p"; done
}
list_item() {   # list_item <id> <group> <label> <note>
  reg "$1" "$2" "$(sum_kb "$TMP/$1.kb")" "$3" "$4" && subs "$1"
}

# ---------- 1) safe ----------

take trash    1 "Trash" "Permanently empties the Trash"
take logs     1 "Logs" "App logs and crash reports in ~/Library/Logs"
take derived  1 "Xcode DerivedData" "Xcode recreates it on the next build"
take brew     1 "Homebrew cache" "Old downloads and package versions (brew cleanup)"
take npm      1 "npm cache" "Downloaded again when you next install packages"
take pnpm     1 "pnpm store" "Only packages no project uses, so it may free less"
take gradle   1 "Gradle cache" "Downloaded again on the next build; skipped while Gradle is running"
take cargo    1 "Cargo registry cache" "Downloaded again on the next build"
take conda    1 "Conda packages" "Only unused packages and archives, so it may free less"
take adobe    1 "Adobe video cache" "Premiere Pro and After Effects rebuild it"
status "browsers and other apps"
wait $PID_apps 2>/dev/null
list_item browsers 1 "Browser caches" "Bookmarks, passwords, history and open tabs stay"
list_item desktop  1 "Chat and desktop app caches" "Slack, Discord, Teams and similar; chats and settings stay"
take caches   1 "App caches" "Other apps recreate them when needed; open apps are skipped"

# ---------- projects found in the home folder ----------

status "projects in the home folder (may take a while)"
wait $PID_scan 2>/dev/null

# a project is "active" if any of its files changed in the last NM_DAYS days
proj_active() {
  [ -n "$(find "$1" -maxdepth 3 \( -name node_modules -o -name .git -o -name .turbo -o -name .next \) -prune \
          -o -type f ! -name .DS_Store -mtime -"$NM_DAYS" -print -quit 2>/dev/null)" ]
}
# is the project's relative path in a hidden folder or in ~/Applications?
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

start turbo
take turbo 1 "Turborepo cache" "Recreated by the next turbo run"

# ---------- 2) review before deleting ----------
status "node_modules"
du_list "$TMP/nm" > "$TMP/nodemods.kb"
NM_COUNT=$(grep -c . "$TMP/nm" 2>/dev/null || true)
NM_NOTE="$(plural "$NM_COUNT" project) untouched for ${NM_DAYS}+ days; restore with npm, pnpm or yarn install"
[ "$NM_ACTIVE" -gt 0 ] && [ "$APP" -ne 1 ] && NM_NOTE="$NM_NOTE; $(plural "$NM_ACTIVE" "active project") left alone"
reg nodemods 2 "$(sum_kb "$TMP/nodemods.kb")" "node_modules of old projects" "$NM_NOTE" && subs nodemods

take spotify 2 "Spotify downloads and cache" "Songs you saved for offline listening download again"

DOCKER_OK=0
if has docker; then
  take docker 2 "Docker images and build cache" "Unused ones only; containers and volumes stay"
  if [ -e "$TMP/docker_ok" ]; then
    DOCKER_OK=1
  else
    note "Docker is not running. Start Docker Desktop and scan again to include it."
  fi
fi

status "~/.cache"
wait $PID_dotcache 2>/dev/null
if [ "$APP" -eq 1 ]; then awk -F'\t' '$1>1024' "$TMP/dotcache" > "$TMP/dotcache.kb"; else cp "$TMP/dotcache" "$TMP/dotcache.kb"; fi
reg dotcache 2 "$(sum_kb "$TMP/dotcache.kb")" "Tool and model caches" \
  "Folders in ~/.cache; large models take a while to download again" && subs dotcache

take devsupport 2 "Xcode DeviceSupport" "Downloaded again when you connect a device"
[ "$HAS_SIMS" -eq 1 ] && take sims 2 "Unavailable iOS simulators" "For iOS versions you no longer have"
take gomod  2 "Go modules" "Downloaded again on the next build"
take iosupd 2 "Old iOS and iPadOS updates" "Finder downloads them again if needed"

# ---------- 3) the user's own files ----------

status "old and large files"
: > "$TMP/bigfiles.old"
while IFS= read -r p; do old_big_file "$p" && printf '%s\n' "$p" >> "$TMP/bigfiles.old"; done < "$TMP/big"
added_before 180 "$TMP/bigfiles.old" > "$TMP/bigfiles.list"
du_list "$TMP/bigfiles.list" | awk -F'\t' '$1>1024' > "$TMP/bigfiles.kb"   # files that are only in iCloud take no space here
wait $PID_installers $PID_downloads $PID_screenshots $PID_leftovers 2>/dev/null
list_item bigfiles    3 "Large files" "500 MB or more, not opened for 6 months"
list_item downloads   3 "Old downloads" "In Downloads for more than 90 days"
list_item installers  3 "Installers in Downloads" "You can download them again"
list_item screenshots 3 "Old screenshots" "Screenshots and screen recordings older than 30 days"
list_item leftovers   3 "Data of deleted apps" "No app from the same maker is on this Mac any more"

# ---------- 4) only the user can decide ----------

status "apps and backups"
wait $PID_unused_apps 2>/dev/null
n=$(grep -c . "$TMP/unused_apps.kb")
names=$(sort -nr "$TMP/unused_apps.kb" | head -3 | cut -f2 | sed 's|.*/||; s|\.app$||' | paste -sd '|' - | sed 's/|/, /g')
[ "$n" -gt 3 ] && names="$names and $((n - 3)) more"
look unused "$(sum_kb "$TMP/unused_apps.kb")" "Apps not opened for 6 months" "$names" "/Applications"
look macos "$(size_kb "/Applications/Install macOS"*.app)" "macOS installers" "Needed only to install macOS again; in Applications" "/Applications"
p="$H/Library/Application Support/MobileSync/Backup"
look backups "$(size_kb "$p")" "iPhone and iPad backups" "Finder → your device → Manage Backups" "$p"
p="$H/Library/Developer/Xcode/Archives"
look archives "$(size_kb "$p")" "Xcode Archives" "Xcode → Window → Organizer; keep released versions" "$p"
if [ "$NO_FDA" -eq 0 ]; then
  p="$H/Library/Messages/Attachments"
  look messages "$(size_kb "$p")" "Messages attachments" "Messages → Settings → Keep messages: One Year" "$p"
  p="$H/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
  look mail "$(size_kb "$p")" "Mail attachments" "Quit Mail, then delete what you do not need" "$p"
fi

TMS=0
if [ "$APP" -eq 1 ]; then
  wait $PID_busy 2>/dev/null
  emit BUSY "$(cat "$TMP/kb.busy" "$TMP/apps.busy_kb" | sum_kb)" "$(paste -sd '|' "$TMP/apps.busy_names" | sed 's/|/, /g')"
  while IFS= read -r line; do emit INFO "$line"; done < "$TMP/notes"
else
  TMS=$(tmutil listlocalsnapshots / 2>/dev/null | grep -c 'com.apple' || true)
fi

clear_status

# =============================================================
#  REPORT
# =============================================================

GROUP_SUM=0
print_group() {   # print_group <group> <title> <color>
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
  printf '  %10s  %stotal%s\n' "$(human "$sum")" "$B" "$N"
  GROUP_SUM=$sum
}

print_group 1 "✅ SAFE (caches, Trash, logs – recreated as needed)" "$G"
SAFE=$GROUP_SUM
print_group 2 "🔍 REVIEW (each item is asked about separately)" "$Y"
REVIEW=$GROUP_SUM
print_group 3 "📁 YOUR FILES (you choose; moved to the Trash, not deleted)" "$C"

if [ -s "$TMP/manual" ]; then
  echo
  echo "${B}${C}📋 MANUAL – the script never deletes these${N}"
  sort -nr "$TMP/manual" | while IFS="$TAB" read -r kb label hint; do
    printf '  %10s  %s\n' "$(human "$kb")" "$label"
    printf '  %10s  %s↳ %s%s\n' '' "$D" "$hint" "$N"
  done
fi

du_list "$TMP/big" | awk -F'\t' '$1>1048576' | sort -nr | head -10 > "$TMP/big.kb"
if [ -s "$TMP/big.kb" ]; then
  echo
  echo "${B}${C}📦 Largest files (>1 GB) outside ~/Library – informational only${N}"
  while IFS="$TAB" read -r kb path; do printf '  %10s  %s\n' "$(human "$kb")" "$(tilde "$path")"; done < "$TMP/big.kb"
fi

if [ "${TMS:-0}" -gt 0 ]; then
  note "Time Machine local snapshots: $TMS – macOS deletes them itself when space is needed."
fi
if [ -s "$TMP/notes" ]; then
  echo
  while IFS= read -r line; do echo "${D}ℹ $line${N}"; done < "$TMP/notes"
fi

echo
echo "${B}──────────────────────────────────────────────${N}"
printf '  Safe:               %s%s%s\n' "$G$B" "$(human "$SAFE")" "$N"
printf '  After review:       %s%s%s\n' "$Y$B" "$(human "$REVIEW")" "$N"
printf '  Total potential:    %s%s%s  (free %s → up to %s)\n' "$B" "$(human $((SAFE + REVIEW)))" "$N" \
  "$(human "$DISK_FREE")" "$(human $((DISK_FREE + SAFE + REVIEW)))"
echo "${B}──────────────────────────────────────────────${N}"

if [ "$MODE" = dry ]; then
  echo "${D}Nothing was deleted. To clean, run: $0 --clean${N}"
  echo
  exit 0
fi

# =============================================================
#  CLEANING
# =============================================================

[ "$CNT" -gt 0 ] || { echo "Nothing worth cleaning. 🎉"; emit READY; exit 0; }
if [ ! -t 0 ] && [ "$YES" -ne 1 ]; then
  echo "To clean, run the script in Terminal (or add --yes for the safe group only)."
  exit 1
fi

# ---------- selection ----------

preview_list() {   # preview_list <file> <max> [strip_suffix]
  local total p
  total=$(grep -c . "$1" 2>/dev/null || true)
  head -n "$2" "$1" | while IFS= read -r p; do
    printf '              %s· %s%s\n' "$D" "$(tilde "${p%"${3:-}"}")" "$N"
  done
  [ "$total" -gt "$2" ] && printf '              %s… and %s more%s\n' "$D" "$((total - $2))" "$N"
  return 0
}

pick_list() {   # pick_list <idx> <min kb>   choose entries by number; keeps the choice in $TMP/<id>.kb
  local idx=$1 id=${IT_ID[$1]} i=0 a n kb p shown=40 total
  sort -nr "$TMP/$id.kb" | awk -F'\t' -v min="$2" '$1>min' > "$TMP/pick"
  : > "$TMP/picked"
  total=$(grep -c . "$TMP/pick")
  [ "$total" -gt 0 ] || return 0
  while IFS="$TAB" read -r kb p; do
    i=$((i + 1)); [ $i -le $shown ] || break
    printf '      %3d) %10s  %s\n' "$i" "$(human "$kb")" "$(tilde "$p")"
  done < "$TMP/pick"
  [ "$total" -gt $shown ] && printf '              %s… and %s more, included in "all"%s\n' "$D" "$((total - shown))" "$N"
  printf '%s' "              Numbers (e.g. 1 3), 'all', or Enter to skip: "
  a=""; IFS= read -r a || a=""
  case "$a" in
    "") return 0 ;;
    all|All|ALL) cp "$TMP/pick" "$TMP/picked" ;;
    *) set -f
       for n in $(printf '%s' "$a" | tr ',' ' '); do
         case "$n" in ''|*[!0-9]*) continue ;; esac
         [ "$n" -ge 1 ] && [ "$n" -le "$total" ] && [ "$n" -le $shown ] || continue
         sed -n "$((10#$n))p" "$TMP/pick" >> "$TMP/picked"
       done
       set +f
       sort -u "$TMP/picked" -o "$TMP/picked" ;;
  esac
  [ -s "$TMP/picked" ] || return 0
  cp "$TMP/picked" "$TMP/$id.kb"
  IT_KB[$idx]=$(sum_kb "$TMP/picked")
  IT_SEL[$idx]=1
}

select_in_terminal() {
  # ---------- running apps ----------

  RUN=$(running_apps)
  if [ -n "$RUN" ] && [ "$ALL" -ne 1 ]; then
    echo
    echo "${Y}Running:${N} $RUN"
    echo "  It is best to quit them. If they stay open, their caches are skipped."
    if [ -t 0 ]; then
      while :; do
        printf '  Quit them, then press Enter (or type s to skip this step): '
        a=""; IFS= read -r a || break
        case "$a" in s|S) break ;; esac
        RUN=$(running_apps)
        [ -z "$RUN" ] && { echo "  ${G}✓ All closed.${N}"; break; }
        echo "  Still running: $RUN"
      done
    fi
  fi

  # ---------- selection ----------

  SAFE_LIST=$(group_rows 1)
  if [ -n "$SAFE_LIST" ]; then
    choice=""
    if [ "$YES" -eq 1 ]; then
      choice=y
    else
      echo
      printf '%s' "${B}Clean ✅ SAFE ($(human "$SAFE"))?${N}  [y = all · p = pick one by one · Enter = skip] "
      IFS= read -r choice || choice=""
    fi
    case "$choice" in
      y|Y|yes|Yes|YES) for idx in $SAFE_LIST; do IT_SEL[$idx]=1; done ;;
      p|P) for idx in $SAFE_LIST; do
             ask "  $(human "${IT_KB[$idx]}")  ${IT_LBL[$idx]}? [y/N] " && IT_SEL[$idx]=1
           done ;;
    esac
  fi

  REVIEW_LIST="$(group_rows 2) $(group_rows 3)"
  [ "$REVIEW_LIST" = " " ] && REVIEW_LIST=""
  if [ -n "$REVIEW_LIST" ]; then
    if [ "$ALL" -eq 1 ]; then
      for idx in $REVIEW_LIST; do   # the user's own files are never touched without asking
        if [ "${IT_GRP[$idx]}" = 2 ] || [ "${IT_ID[$idx]}" = installers ]; then IT_SEL[$idx]=1; fi
      done
    elif [ -t 0 ]; then
      echo
      echo "${B}${Y}🔍 Items to review – asking about each one:${N}"
      for idx in $REVIEW_LIST; do
        echo
        printf '  %s%10s  %s%s\n' "$B" "$(human "${IT_KB[$idx]}")" "${IT_LBL[$idx]}" "$N"
        printf '              %s%s%s\n' "$D" "${IT_NOTE[$idx]}" "$N"
        if [ "${IT_GRP[$idx]}" = 3 ]; then pick_list "$idx" 0; continue; fi
        case "${IT_ID[$idx]}" in
          dotcache) pick_list "$idx" 10240; continue ;;
          nodemods) preview_list "$TMP/nm" 8 "/node_modules" ;;
        esac
        ask "              Delete? [y/N] " && IT_SEL[$idx]=1
      done
    else
      echo "${D}REVIEW items are skipped – there is no terminal to ask in.${N}"
    fi
  fi
}

LISTS="browsers desktop nodemods dotcache bigfiles downloads installers screenshots leftovers"

# keep only the entries that the app selected AND that this scan found
narrow() {   # narrow <id>
  local idx
  idx=$(idx_of "$1") || return 0
  [ "${IT_SEL[$idx]}" = 1 ] || return 0
  awk -F'\t' -v id="$1" 'FNR==NR { if ($1==id) want[$2]=1; next } ($2 in want)' \
    "$TMP/want_subs" "$TMP/$1.kb" > "$TMP/$1.sel"
  mv "$TMP/$1.sel" "$TMP/$1.kb"
  IT_KB[$idx]=$(sum_kb "$TMP/$1.kb")
  [ -s "$TMP/$1.kb" ] || IT_SEL[$idx]=0
}

# protocol: "item <id>", "sub <id><TAB><path>", then "go"
select_in_app() {
  local line idx go=0
  : > "$TMP/want_subs"
  emit READY
  while IFS= read -r line <&3; do
    case "$line" in
      go)       go=1; break ;;
      "item "*) idx=$(idx_of "${line#item }") && IT_SEL[$idx]=1 ;;
      "sub "*)  printf '%s\n' "${line#sub }" >> "$TMP/want_subs" ;;
    esac
  done
  [ "$go" -eq 1 ] || exit 0   # the app was closed: delete nothing
  for line in $LISTS; do narrow "$line"; done
}

if [ "$APP" -eq 1 ]; then select_in_app; else select_in_terminal; fi
cut -f2 "$TMP/nodemods.kb" > "$TMP/nm"

TOTAL_SEL=0; TOTAL_MOVE=0; ANY=0; i=0
while [ $i -lt $CNT ]; do
  if [ "${IT_SEL[$i]}" = 1 ]; then
    ANY=1
    if [ "${IT_GRP[$i]}" = 3 ]; then TOTAL_MOVE=$((TOTAL_MOVE + IT_KB[i])); else TOTAL_SEL=$((TOTAL_SEL + IT_KB[i])); fi
  fi
  i=$((i + 1))
done
[ "$ANY" -eq 1 ] || { echo; echo "Nothing selected – nothing was deleted."; emit RESULT 0 "$DISK_FREE" "$DISK_FREE" 0; exit 0; }

if [ "$YES" -ne 1 ]; then
  echo
  a="Ready to delete ~$(human "$TOTAL_SEL")"
  [ "$TOTAL_MOVE" -gt 0 ] && a="$a and to move ~$(human "$TOTAL_MOVE") to the Trash"
  ask "${B}$a. Proceed? [y/N]${N} " \
    || { echo "Cancelled – nothing was deleted."; exit 0; }
fi

# ---------- execution ----------

: > "$TMP/log"; : > "$TMP/details"

empty_caches() {
  local p n
  list_open
  n=$(cache_dirs busy | tr -cd '\0' | wc -c | tr -d ' ')
  while IFS= read -r -d '' p; do remove_path "$p"; done < <(cache_dirs free)
  [ "$n" -gt 0 ] && R_MSG="skipped $(plural "$n" folder) of open apps"
  return 0
}

clean_apps() {   # clean_apps <browsers|desktop>
  local item name busy dir skipped=""
  cut -f2 "$TMP/$1.kb" > "$TMP/$1.names"
  list_open
  app_dirs > "$TMP/appdirs"
  while IFS="$TAB" read -r item name busy dir; do
    [ "$item" = "$1" ] && grep -Fxq -- "$name" "$TMP/$1.names" || continue
    if [ "$busy" = 1 ]; then
      case ", $skipped, " in *", $name, "*) ;; *) skipped="${skipped:+$skipped, }$name" ;; esac
      continue
    fi
    empty_dir "$dir"
  done < "$TMP/appdirs"
  [ -n "$skipped" ] && R_MSG="skipped open apps: $skipped"
  return 0
}

clean_nodemods() {
  local p n=0
  while IFS= read -r p; do
    [ "${p##*/}" = node_modules ] || continue
    [ -L "$p" ] && continue
    [ -f "${p%/node_modules}/package.json" ] || continue
    proj_active "${p%/node_modules}" && continue   # changed since the scan
    remove_path "$p"; n=$((n + 1))
    printf 'deleted: %s\n' "$p" >> "$TMP/details"
  done < "$TMP/nm"
  R_MSG=$(plural "$n" project)
}

files_to_trash() {   # files_to_trash <id>   MOVED_KB = what really went to the Trash
  local f kb n=0 bad=0
  MOVED_KB=0
  while IFS="$TAB" read -r kb f; do
    { [ -e "$f" ] && [ ! -L "$f" ]; } || continue
    if to_trash "$f"; then
      n=$((n + 1)); MOVED_KB=$((MOVED_KB + kb)); printf 'in Trash: %s\n' "$f" >> "$TMP/details"
    else bad=$((bad + 1)); fi
  done < "$TMP/$1.kb"
  R_MSG="$n moved to the Trash"
  [ "$bad" -gt 0 ] && R_MSG="$R_MSG, $bad failed (Full Disk Access?)"
  return 0
}

run_item() {
  R_MSG=""
  case "$1" in
    trash)   empty_dir "$H/.Trash" ;;
    logs)    empty_dir "$H/Library/Logs" ;;
    caches)  empty_caches ;;
    derived) if app_running Xcode; then R_MSG="Xcode is running"; return 1; fi
             empty_dir "$H/Library/Developer/Xcode/DerivedData" ;;
    brew)    brew cleanup --prune=all >/dev/null 2>&1 ;;
    npm)     if has npm; then npm cache clean --force >/dev/null 2>&1; else remove_path "$H/.npm/_cacache"; fi ;;
    pnpm)    pnpm store prune >/dev/null 2>&1 ;;
    gradle)  if pgrep -f GradleDaemon >/dev/null 2>&1; then R_MSG="Gradle daemon is running – ./gradlew --stop"; return 1; fi
             remove_path "$H/.gradle/caches" ;;
    cargo)   remove_path "$H/.cargo/registry/cache" ;;
    conda)   "$CONDA_BIN" clean --all -y >/dev/null 2>&1 ;;
    browsers|desktop) clean_apps "$1" ;;
    adobe)   if pgrep -f '/Adobe (Premiere|After Effects|Media Encoder|Audition)' >/dev/null 2>&1; then R_MSG="Adobe app is open"; return 1; fi
             empty_dir "$ADOBE/Media Cache Files"; empty_dir "$ADOBE/Media Cache"; empty_dir "$ADOBE/Peak Files" ;;
    spotify) if app_running Spotify; then R_MSG="Spotify is open"; return 1; fi
             empty_dir "$SPOTIFY" ;;
    turbo)   while IFS= read -r p; do
               case "$p" in */.turbo/cache) remove_path "$p" ;; esac
             done < "$TMP/turbo" ;;
    docker)  if [ "$DOCKER_OK" -ne 1 ] || ! docker info >/dev/null 2>&1; then R_MSG="Docker is not running"; return 1; fi
             docker image prune -a -f >/dev/null 2>&1
             docker builder prune -a -f >/dev/null 2>&1 ;;
    nodemods) clean_nodemods ;;
    dotcache) while IFS="$TAB" read -r _ p; do
               case "$p" in "$H/.cache/"*) remove_path "$p"; printf 'deleted: %s\n' "$p" >> "$TMP/details" ;; esac
             done < "$TMP/dotcache.kb" ;;
    devsupport) empty_dir "$H/Library/Developer/Xcode/iOS DeviceSupport"
                empty_dir "$H/Library/Developer/Xcode/watchOS DeviceSupport" ;;
    sims)    xcrun simctl delete unavailable >/dev/null 2>&1 ;;
    gomod)   go clean -modcache >/dev/null 2>&1 ;;
    iosupd)  empty_dir "$H/Library/iTunes/iPhone Software Updates"
             empty_dir "$H/Library/iTunes/iPad Software Updates" ;;
    installers|downloads|screenshots|bigfiles|leftovers) files_to_trash "$1" ;;
  esac
  return 0
}

# Trash first, the user's files last (so they end up in the Trash instead of being deleted right away)
EXEC_ORDER="trash logs caches browsers desktop adobe derived brew npm pnpm gradle cargo conda turbo
            docker nodemods dotcache devsupport sims gomod iosupd spotify
            installers downloads screenshots bigfiles leftovers"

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
  emit RUN "$id"
  if run_item "$id"; then
    [ -t 1 ] && printf '\r\033[K'
    if [ "${IT_GRP[$idx]}" = 3 ]; then
      kb=$MOVED_KB; [ "$kb" -gt 0 ] && MOVED=1
    else   # measure again: tools and open apps may keep part of it
      kb=$(cur_kb "$id"); kb=$((IT_KB[idx] - ${kb:-0})); [ "$kb" -lt 0 ] && kb=0
      DONE_KB=$((DONE_KB + kb))
    fi
    emit OK "$id" "$kb" "$R_MSG"
    printf '  %s✓%s %10s  %s%s\n' "$G" "$N" "$(human "$kb")" "$label" "${R_MSG:+  $D($R_MSG)$N}"
    printf 'OK\t%s\t%s\t%s\n' "$(human "$kb")" "$label" "$R_MSG" >> "$TMP/log"
  else
    [ -t 1 ] && printf '\r\033[K'
    printf '  %s⤼%s %10s  %s  %s(skipped: %s)%s\n' "$Y" "$N" "" "$label" "$D" "$R_MSG" "$N"
    printf 'SKIP\t-\t%s\t%s\n' "$label" "$R_MSG" >> "$TMP/log"
    emit SKIP "$id" "$R_MSG"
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

# ---------- result ----------

sleep 2
AFTER=$(free_kb)
FREED=$((AFTER - BEFORE)); [ "$FREED" -lt 0 ] && FREED=0
emit RESULT "$DONE_KB" "$BEFORE" "$AFTER" "$MOVED"

echo
echo "${B}──────────────────────────────────────────────${N}"
printf '  Cleaned:         %s%s%s\n' "$G$B" "$(human "$DONE_KB")" "$N"
printf '  Free before:     %s\n' "$(human "$BEFORE")"
printf '  Free now:        %s%s%s\n' "$B" "$(human "$AFTER")" "$N"
echo "${B}──────────────────────────────────────────────${N}"
[ "$MOVED" -eq 1 ] && echo "${Y}Your files are in the Trash – empty it once you are sure you do not need them.${N}"
[ -n "$LOG" ] && echo "${D}Log of what was done: $(tilde "$LOG")${N}"
if [ "$FREED" -lt $((DONE_KB / 2)) ]; then
  echo "${D}Freed space sometimes does not show up right away: Time Machine local snapshots hold on"
  echo "to deleted files for a while and macOS clears them itself. Manually: tmutil thinlocalsnapshots / 999999999999 4${N}"
fi
echo
