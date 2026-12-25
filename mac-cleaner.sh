#!/bin/bash
# =============================================================
#  mac-cleaner.sh – review and safely free up disk space on a Mac
#
#  Usage:
#    ./mac-cleaner.sh                 preview (DRY RUN) – nothing is deleted
#    ./mac-cleaner.sh --clean         preview, then clean with confirmation
#    ./mac-cleaner.sh --clean --yes   safe group without asking; items under
#                                     "review" are always asked one by one
#    ./mac-cleaner.sh --all           deletes EVERYTHING the script can clean,
#                                     without asking
#    ./mac-cleaner.sh --app           used by the app: lists the items, then
#                                     waits on stdin for what to delete
#    --days N                         node_modules only from projects you have
#                                     not touched for N+ days (default 30)
#
#  Safety:
#    • works only inside your home folder and refuses to run as root (sudo)
#    • NEVER touches: iPhone backups, Messages, Mail, Photos, documents,
#      Xcode Archives, Docker containers and volumes
#    • installers (.dmg/.pkg) in Downloads are moved to the Trash – restorable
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
  local f=$1 base dest
  in_home "$f" || return 1
  if has trash && trash "$f" >/dev/null 2>&1 && [ ! -e "$f" ]; then return 0; fi
  base=${f##*/}; dest="$H/.Trash/$base"
  [ -e "$dest" ] && dest="$H/.Trash/${base%.*} $(date +%H%M%S).${base##*.}"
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

WATCH_APPS="Safari,Google Chrome,Firefox,Arc,Brave Browser,Microsoft Edge,Slack,Discord,Visual Studio Code,Cursor,Xcode,Android Studio"
app_running() { pgrep -f "/$1\\.app/Contents/MacOS/" >/dev/null 2>&1; }
running_apps() {
  local IFS=',' a out=""
  for a in $WATCH_APPS; do app_running "$a" && out="${out:+$out, }$a"; done
  printf '%s' "$out"
}

# names of folders in ~/Library/Caches that belong to running apps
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

# caches in ~/Library/Caches that are never touched (iCloud, downloads in progress)
CACHE_KEEP="CloudKit com.apple.bird com.apple.cloudd com.apple.nsurlsessiond com.apple.iCloudHelper"
cache_keep() { case " $CACHE_KEEP " in *" $1 "*) return 0 ;; esac; return 1; }

# ---------- item list ----------
# group 1 = safe, group 2 = review (each item is asked about separately)

CNT=0
reg() {   # reg <id> <group> <kb> <label> <note>
  [ "${3:-0}" -gt 1024 ] 2>/dev/null || return 1   # ignore < 1 MB
  IT_ID[$CNT]=$1; IT_GRP[$CNT]=$2; IT_KB[$CNT]=$3; IT_LBL[$CNT]=$4; IT_NOTE[$CNT]=$5; IT_SEL[$CNT]=0
  emit ITEM "$1" "$2" "$3" "$4" "$5"
  CNT=$((CNT + 1))
  return 0
}
manual() {  # informational only – the script does not delete this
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
  echo "${Y}⚠ No Full Disk Access – Trash, Mail and Messages will not be measured.${N}"
  emit WARN fda
fi

# ---------- what each item covers ----------
# cur_kb is used twice: for the scan, and after cleaning to see what was really freed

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

# electron_kb <all|free|busy>   free = apps that are closed, busy = apps that are open
electron_kb() {
  local app sub last="" busy=0 kb=0
  while IFS='|' read -r app sub; do
    [ -n "$sub" ] || continue
    if [ "$1" != all ]; then
      [ "$app" = "$last" ] || { last=$app; busy=0; app_running "$app" && busy=1; }
      case "$1$busy" in free1|busy0) continue ;; esac
    fi
    kb=$((kb + $(size_kb "$H/Library/Application Support/$sub")))
  done <<EOF
$ELECTRON
EOF
  echo "$kb"
}

# folders in ~/Library/Caches covered by "App caches", NUL-separated.
# Left out: system caches (CACHE_KEEP) and tools that have their own item, such as Homebrew.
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
    electron)   electron_kb "$SCOPE" ;;
    caches)     caches_kb "$SCOPE" ;;
    turbo)      size_list_kb "$TMP/turbo" ;;
    nodemods)   size_list_kb "$TMP/nm" ;;
    docker)     docker info >/dev/null 2>&1 && : > "$TMP/docker_ok" && docker_kb ;;
    dotcache)   cut -f2 "$TMP/dc_sel" > "$TMP/dc_paths"; size_list_kb "$TMP/dc_paths" ;;
    devsupport) size_kb "$H/Library/Developer/Xcode/iOS DeviceSupport" "$H/Library/Developer/Xcode/watchOS DeviceSupport" ;;
    sims)       sed "s|^|$H/Library/Developer/CoreSimulator/Devices/|" "$TMP/sims" > "$TMP/sim_paths"; size_list_kb "$TMP/sim_paths" ;;
    iosupd)     size_kb "$H/Library/iTunes/iPhone Software Updates" "$H/Library/iTunes/iPad Software Updates" ;;
  esac
}

# ---------- start all measurements at once ----------

start() { ( cur_kb "$1" > "$TMP/kb.$1" ) & eval "PID_$1=$!"; }
take() {   # take <id> <group> <label> <note>   waits for the job and lists the item
  status "$3"
  eval "wait \$PID_$1" 2>/dev/null
  reg "$1" "$2" "$(cat "$TMP/kb.$1" 2>/dev/null)" "$3" "$4"
}

# one pass over home: node_modules, .turbo and (for the terminal report) files > 1 GB
: > "$TMP/scan"
if [ "$APP" -eq 1 ]; then
  find "$H" -xdev \( -path "$H/Library" -o -path "$H/Applications" -o -name '*.app' \
              -o -name '*.photoslibrary' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
    -o -type d \( -name node_modules -o -name .turbo \) -prune -print \
    -o -type d -name '.*' -prune 2>/dev/null > "$TMP/scan" &
else
  find "$H" -xdev \( -path "$H/Library" -o -path "$H/.Trash" -o -name '*.app' \
              -o -name '*.photoslibrary' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
    -o -type d \( -name node_modules -o -name .turbo \) -prune -print \
    -o -type f -size +1G -print 2>/dev/null > "$TMP/scan" &
fi
PID_scan=$!

: > "$TMP/dotcache"; : > "$TMP/dc_sel"; : > "$TMP/sims"
if [ -d "$H/.cache" ] && [ ! -L "$H/.cache" ]; then
  find "$H/.cache" -mindepth 1 -maxdepth 1 -exec du -sk {} + 2>/dev/null | sort -nr > "$TMP/dotcache" &
fi
PID_dotcache=$!

status "installed tools"
pids=""
for id in $TOOLS; do ( tool_path "$id" > "$TMP/path.$id" ) & pids="$pids $!"; done
wait $pids
for id in $TOOLS; do   # tool caches inside ~/Library/Caches are not part of "App caches"
  p=$(cat "$TMP/path.$id")
  case "$p" in "$H/Library/Caches/"?*) p=${p#"$H/Library/Caches/"}; printf '%s\n' "${p%%/*}" ;; esac
done > "$TMP/toolcaches"

HAS_SIMS=0
# simctl only if simulators exist (otherwise xcrun may open the tools installer)
if [ -d "$H/Library/Developer/CoreSimulator/Devices" ] && has xcrun; then
  HAS_SIMS=1
  xcrun simctl list devices unavailable 2>/dev/null \
    | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' > "$TMP/sims"
fi

for id in trash logs derived $TOOLS electron caches devsupport iosupd; do start "$id"; done
[ "$HAS_SIMS" -eq 1 ] && start sims
has docker && start docker
if [ "$APP" -eq 1 ]; then
  ( echo $(( $(caches_kb busy) + $(electron_kb busy) )) > "$TMP/kb.busy" ) & PID_busy=$!
fi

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
take electron 1 "Slack, Discord, VS Code and Cursor caches" "Apps recreate them; open apps are skipped"
take caches   1 "App caches" "Apps recreate ~/Library/Caches; open apps are skipped"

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
# items with a list of folders or files: "kb<TAB>path" is kept in $TMP/<id>.kb

subs() {   # subs <id>   sends the list to the app, biggest first
  local kb p
  [ "$APP" -eq 1 ] || return 0
  sort -nr "$TMP/$1.kb" | while IFS="$TAB" read -r kb p; do emit SUB "$1" "$kb" "$p"; done
}

status "node_modules"
du_list "$TMP/nm" > "$TMP/nodemods.kb"
NM_COUNT=$(grep -c . "$TMP/nm" 2>/dev/null || true)
NM_NOTE="$(plural "$NM_COUNT" project) untouched for ${NM_DAYS}+ days; restore with npm, pnpm or yarn install"
[ "$NM_ACTIVE" -gt 0 ] && [ "$APP" -ne 1 ] && NM_NOTE="$NM_NOTE; $(plural "$NM_ACTIVE" "active project") left alone"
reg nodemods 2 "$(sum_kb "$TMP/nodemods.kb")" "node_modules of old projects" "$NM_NOTE" && subs nodemods

status "installers in Downloads"
find "$H/Downloads" -mindepth 1 -maxdepth 1 -type f \( -iname '*.dmg' -o -iname '*.pkg' \) -print 2>/dev/null > "$TMP/inst"
du_list "$TMP/inst" > "$TMP/installers.kb"
reg installers 2 "$(sum_kb "$TMP/installers.kb")" "Installers in Downloads" \
  "Moved to the Trash, so you can restore them" && subs installers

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

if [ "$APP" -eq 1 ]; then
  wait $PID_busy 2>/dev/null
  emit BUSY "$(cat "$TMP/kb.busy")" "$(running_apps)"
  while IFS= read -r line; do emit INFO "$line"; done < "$TMP/notes"
fi

# ---------- 3) informational only ----------

TMS=0
if [ "$APP" -ne 1 ]; then
  status "old files in Downloads"
  manual "Downloads: older than 90 days" \
    "$(find "$H/Downloads" -mindepth 1 -maxdepth 1 -mtime +90 ! -iname '*.dmg' ! -iname '*.pkg' -exec du -sk {} + 2>/dev/null | awk '{s+=$1} END{print s+0}')" \
    "open ~/Downloads – sort by date and review"
  status "Xcode Archives"
  manual "Xcode Archives" "$(size_kb "$H/Library/Developer/Xcode/Archives")" \
    "Xcode → Window → Organizer (keep the archives of released versions)"
  status "iPhone backups"
  manual "iPhone/iPad backups" "$(size_kb "$H/Library/Application Support/MobileSync/Backup")" \
    "Finder → your device → Manage Backups"
  status "Mail"
  manual "Mail attachments" "$(size_kb "$H/Library/Containers/com.apple.mail/Data/Library/Mail Downloads")" \
    "quit Mail, then delete the contents of the folder by hand"
  status "Messages"
  manual "Messages attachments" "$(size_kb "$H/Library/Messages/Attachments")" \
    "Messages → Settings → Keep messages: 1 Year"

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

if [ -s "$TMP/manual" ]; then
  echo
  echo "${B}${C}📋 MANUAL – the script never deletes these${N}"
  sort -nr "$TMP/manual" | while IFS="$TAB" read -r kb label hint; do
    printf '  %10s  %s\n' "$(human "$kb")" "$label"
    printf '  %10s  %s↳ %s%s\n' '' "$D" "$hint" "$N"
  done
fi

if [ -s "$TMP/big" ]; then
  echo
  echo "${B}${C}📦 Largest files (>1 GB) outside ~/Library – informational only${N}"
  tr '\n' '\0' < "$TMP/big" | xargs -0 du -sk 2>/dev/null | sort -nr | head -10 \
    | while IFS="$TAB" read -r kb path; do
        printf '  %10s  %s\n' "$(human "$kb")" "$(tilde "$path")"
      done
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

pick_dotcache() {
  local idx=$1 i=0 a n kb p total
  awk -F'\t' '$1>10240' "$TMP/dotcache" > "$TMP/dc_list"
  : > "$TMP/dc_sel"
  [ -s "$TMP/dc_list" ] || { echo "              (no subfolders larger than 10 MB)"; return 0; }
  while IFS="$TAB" read -r kb p; do
    i=$((i + 1)); printf '      %3d) %10s  %s\n' "$i" "$(human "$kb")" "$(tilde "$p")"
  done < "$TMP/dc_list"
  total=$i
  printf '%s' "              Numbers to delete (e.g. 1 3), 'all', or Enter to skip: "
  a=""; IFS= read -r a || a=""
  case "$a" in
    "") return 0 ;;
    all|All|ALL) cp "$TMP/dc_list" "$TMP/dc_sel" ;;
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

  REVIEW_LIST=$(group_rows 2)
  if [ -n "$REVIEW_LIST" ]; then
    if [ "$ALL" -eq 1 ]; then
      for idx in $REVIEW_LIST; do
        IT_SEL[idx]=1
        [ "${IT_ID[$idx]}" = dotcache ] && cp "$TMP/dotcache" "$TMP/dc_sel"
      done
    elif [ -t 0 ]; then
      echo
      echo "${B}${Y}🔍 Items to review – asking about each one:${N}"
      for idx in $REVIEW_LIST; do
        echo
        printf '  %s%10s  %s%s\n' "$B" "$(human "${IT_KB[$idx]}")" "${IT_LBL[$idx]}" "$N"
        printf '              %s%s%s\n' "$D" "${IT_NOTE[$idx]}" "$N"
        case "${IT_ID[$idx]}" in
          dotcache)   pick_dotcache "$idx"; continue ;;
          nodemods)   preview_list "$TMP/nm" 8 "/node_modules" ;;
          installers) preview_list "$TMP/inst" 8
                      ask "              Move to Trash? [y/N] " && IT_SEL[$idx]=1
                      continue ;;
        esac
        ask "              Delete? [y/N] " && IT_SEL[$idx]=1
      done
    else
      echo "${D}REVIEW items are skipped – there is no terminal to ask in.${N}"
    fi
  fi
}

# keep only the folders that the app selected AND that this scan found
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
  narrow nodemods; narrow installers; narrow dotcache
  cut -f2 "$TMP/nodemods.kb"   > "$TMP/nm"
  cut -f2 "$TMP/installers.kb" > "$TMP/inst"
  cp "$TMP/dotcache.kb" "$TMP/dc_sel"
}

if [ "$APP" -eq 1 ]; then select_in_app; else select_in_terminal; fi

TOTAL_SEL=0; ANY=0; i=0
while [ $i -lt $CNT ]; do
  if [ "${IT_SEL[$i]}" = 1 ]; then
    ANY=1; [ "${IT_ID[$i]}" = installers ] || TOTAL_SEL=$((TOTAL_SEL + IT_KB[i]))
  fi
  i=$((i + 1))
done
[ "$ANY" -eq 1 ] || { echo; echo "Nothing selected – nothing was deleted."; emit RESULT 0 "$DISK_FREE" "$DISK_FREE" 0; exit 0; }

if [ "$YES" -ne 1 ]; then
  echo
  ask "${B}Ready to delete ~$(human "$TOTAL_SEL"). Proceed? [y/N]${N} " \
    || { echo "Cancelled – nothing was deleted."; exit 0; }
fi

# ---------- execution ----------

: > "$TMP/log"; : > "$TMP/details"

empty_caches() {
  local p n
  n=$(cache_dirs busy | tr -cd '\0' | wc -c | tr -d ' ')
  while IFS= read -r -d '' p; do remove_path "$p"; done < <(cache_dirs free)
  [ "$n" -gt 0 ] && R_MSG="skipped $(plural "$n" folder) of open apps"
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

clean_installers() {
  local f n=0 bad=0
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    if to_trash "$f"; then n=$((n + 1)); printf 'in Trash: %s\n' "$f" >> "$TMP/details"
    else bad=$((bad + 1)); fi
  done < "$TMP/inst"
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
    electron) clean_electron ;;
    turbo)   while IFS= read -r p; do
               case "$p" in */.turbo/cache) remove_path "$p" ;; esac
             done < "$TMP/turbo" ;;
    docker)  if [ "$DOCKER_OK" -ne 1 ] || ! docker info >/dev/null 2>&1; then R_MSG="Docker is not running"; return 1; fi
             docker image prune -a -f >/dev/null 2>&1
             docker builder prune -a -f >/dev/null 2>&1 ;;
    nodemods) clean_nodemods ;;
    dotcache) while IFS="$TAB" read -r _ p; do
               case "$p" in "$H/.cache/"*) remove_path "$p"; printf 'deleted: %s\n' "$p" >> "$TMP/details" ;; esac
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

# Trash first, installers last (so they end up in the Trash instead of being deleted right away)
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
  emit RUN "$id"
  if run_item "$id"; then
    [ -t 1 ] && printf '\r\033[K'
    if [ "$id" = installers ]; then
      kb=${IT_KB[$idx]}; MOVED=1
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
[ "$MOVED" -eq 1 ] && echo "${Y}The installers are in the Trash – empty it once you are sure you do not need them.${N}"
[ -n "$LOG" ] && echo "${D}Log of what was done: $(tilde "$LOG")${N}"
if [ "$FREED" -lt $((DONE_KB / 2)) ]; then
  echo "${D}Freed space sometimes does not show up right away: Time Machine local snapshots hold on"
  echo "to deleted files for a while and macOS clears them itself. Manually: tmutil thinlocalsnapshots / 999999999999 4${N}"
fi
echo
