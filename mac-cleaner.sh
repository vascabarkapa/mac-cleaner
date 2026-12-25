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
#                                     without asking (this is what the app uses)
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
trap 'printf "\n%s\n" "Interrupted." >&2; exit 130' INT TERM

if [ -t 1 ]; then
  B=$'\033[1m'; G=$'\033[32m'; Y=$'\033[33m'; C=$'\033[36m'; D=$'\033[2m'; N=$'\033[0m'
else
  B=; G=; Y=; C=; D=; N=
fi

# ---------- helper functions ----------

human() { awk -v k="${1:-0}" 'BEGIN{if(k<0)k=0;split("KB MB GB TB",u," ");i=1;while(k>=1024&&i<4){k/=1024;i++};printf "%.1f %s",k,u[i]}'; }
free_kb() { df -k / | awk 'NR==2{print $4}'; }
has() { command -v "$1" >/dev/null 2>&1; }
tilde() { case "$1" in "$H"/*) printf '~/%s' "${1#"$H"/}" ;; *) printf '%s' "$1" ;; esac; }

# lines for the app (only with --machine)
emit() { [ "$MACHINE" -eq 1 ] && printf '@%s\n' "$*"; return 0; }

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

# total size of the paths listed in a file (one per line)
size_list_kb() {
  [ -s "$1" ] || { echo 0; return; }
  tr '\n' '\0' < "$1" | xargs -0 du -sk 2>/dev/null | awk '{s+=$1} END{print s+0}'
}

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
  [ "${3:-0}" -gt 1024 ] 2>/dev/null || return 0   # ignore < 1 MB
  IT_ID[$CNT]=$1; IT_GRP[$CNT]=$2; IT_KB[$CNT]=$3; IT_LBL[$CNT]=$4; IT_NOTE[$CNT]=$5; IT_SEL[$CNT]=0
  CNT=$((CNT + 1))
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

# ---------- 1) safe ----------

status "Trash"
reg trash 1 "$(size_kb "$H/.Trash")" "Trash" "permanently empties the Trash"
status "logs"
reg logs 1 "$(size_kb "$H/Library/Logs")" "Logs (~/Library/Logs)" "logs and app crash reports"
status "Xcode DerivedData"
reg derived 1 "$(size_kb "$H/Library/Developer/Xcode/DerivedData")" "Xcode DerivedData" \
  "Xcode recreates it on the next build"

# tool caches – if inside ~/Library/Caches, subtracted from the "other caches"
CACHE_SUB=0
tool() {  # tool <id> <kb> <path> <label> <note>
  case "$3" in "$H/Library/Caches/"*) CACHE_SUB=$((CACHE_SUB + $2)) ;; esac
  reg "$1" 1 "$2" "$4" "$5"
}

if has brew; then
  status "Homebrew"; p=$(brew --cache 2>/dev/null)
  tool brew "$(size_kb "$p")" "$p" "Homebrew cache" "brew cleanup --prune=all (also removes old package versions)"
fi
status "npm"; p="$H/.npm/_cacache"
tool npm "$(size_kb "$p")" "$p" "npm cache" "npm cache clean --force"
if has pnpm; then
  status "pnpm"; p=$(pnpm store path 2>/dev/null)
  tool pnpm "$(size_kb "$p")" "$p" "pnpm store (at most)" "pnpm store prune – only removes packages no project uses"
fi
status "Gradle"; p="$H/.gradle/caches"
tool gradle "$(size_kb "$p")" "$p" "Gradle cache" "downloaded again on build; skipped if the Gradle daemon is running"
status "Cargo"; p="$H/.cargo/registry/cache"
tool cargo "$(size_kb "$p")" "$p" "Cargo registry cache" "downloaded again on build"

CONDA_BIN=""
for c in "${CONDA_EXE:-}" "$(command -v conda 2>/dev/null)" \
         "$H/miniconda3/bin/conda" "$H/anaconda3/bin/conda" "$H/miniforge3/bin/conda" \
         "$H/mambaforge/bin/conda" "$H/opt/miniconda3/bin/conda" "$H/opt/anaconda3/bin/conda"; do
  case "$c" in /*) if [ -f "$c" ] && [ -x "$c" ]; then CONDA_BIN=$c; break; fi ;; esac
done
if [ -n "$CONDA_BIN" ]; then
  status "Conda"; p="$(dirname "$(dirname "$CONDA_BIN")")/pkgs"
  tool conda "$(size_kb "$p")" "$p" "Conda packages (at most)" "conda clean --all – only unused packages and archives"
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
reg electron 1 "$kb" "Slack / Discord / VS Code / Cursor cache" "apps recreate it; running apps are skipped"

status "~/Library/Caches"
for k in $CACHE_KEEP; do CACHE_SUB=$((CACHE_SUB + $(size_kb "$H/Library/Caches/$k"))); done
reg caches 1 "$(( $(size_kb "$H/Library/Caches") - CACHE_SUB ))" "App caches (~/Library/Caches)" \
  "apps recreate them; caches of running apps are skipped"

# ---------- one pass over home: node_modules, .turbo, files > 1 GB ----------

status "projects and large files in the home folder (may take a while)"
find "$H" -xdev \( -path "$H/Library" -o -path "$H/.Trash" -o -name '*.app' \
            -o -name '*.photoslibrary' -o -name '*.musiclibrary' -o -name '*.tvlibrary' \) -prune \
  -o -type d \( -name node_modules -o -name .turbo \) -prune -print \
  -o -type f -size +1G -print 2>/dev/null > "$TMP/scan"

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

status "Turborepo cache"
reg turbo 1 "$(size_list_kb "$TMP/turbo")" "Turborepo cache (.turbo/cache)" "turbo recreates it"

# ---------- 2) review before deleting ----------

status "Downloads installers"
find "$H/Downloads" -mindepth 1 -maxdepth 1 -type f \( -iname '*.dmg' -o -iname '*.pkg' \) -print 2>/dev/null > "$TMP/inst"
reg installers 2 "$(size_list_kb "$TMP/inst")" "Downloads: installers (.dmg/.pkg)" \
  "moved to the Trash – you can restore them"

status "node_modules"
NM_COUNT=$(grep -c . "$TMP/nm" 2>/dev/null || true)
NM_NOTE="restore them with npm/pnpm/yarn install"
[ "$NM_ACTIVE" -gt 0 ] && NM_NOTE="$NM_NOTE; $NM_ACTIVE active project(s) left alone"
reg nodemods 2 "$(size_list_kb "$TMP/nm")" "node_modules ($NM_COUNT project(s) untouched for ${NM_DAYS}+ days)" "$NM_NOTE"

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
    reg docker 2 "${kb:-0}" "Docker: unused images and build cache" \
      "containers and volumes STAY; images are downloaded again when needed"
  else
    note "Docker is not running – start Docker Desktop and run the script again for the Docker part."
  fi
fi

if [ -d "$H/.cache" ] && [ ! -L "$H/.cache" ]; then
  status "~/.cache"
  find "$H/.cache" -mindepth 1 -maxdepth 1 -exec du -sk {} + 2>/dev/null | sort -nr > "$TMP/dotcache"
  reg dotcache 2 "$(awk '{s+=$1} END{print s+0}' "$TMP/dotcache")" "~/.cache (models, tools…)" \
    "you pick subfolders; e.g. HuggingFace models have to be downloaded again (slow)"
fi

status "Xcode DeviceSupport"
reg devsupport 2 "$(size_kb "$H/Library/Developer/Xcode/iOS DeviceSupport" "$H/Library/Developer/Xcode/watchOS DeviceSupport")" \
  "Xcode DeviceSupport" "Xcode downloads it again when you connect a device"

# simctl only if simulators exist (otherwise xcrun may open the tools installer)
if [ -d "$H/Library/Developer/CoreSimulator/Devices" ] && has xcrun; then
  status "iOS simulators"
  xcrun simctl list devices unavailable 2>/dev/null \
    | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' > "$TMP/sims"
  kb=0
  while IFS= read -r u; do kb=$((kb + $(size_kb "$H/Library/Developer/CoreSimulator/Devices/$u"))); done < "$TMP/sims"
  reg sims 2 "$kb" "Unavailable iOS simulators" "xcrun simctl delete unavailable – simulators for iOS versions you no longer have"
fi

if has go; then
  status "Go modules"; p=$(go env GOMODCACHE 2>/dev/null); [ -n "$p" ] || p="$H/go/pkg/mod"
  reg gomod 2 "$(size_kb "$p")" "Go modules" "go clean -modcache – downloaded again on build"
fi

status "iOS update files"
reg iosupd 2 "$(size_kb "$H/Library/iTunes/iPhone Software Updates" "$H/Library/iTunes/iPad Software Updates")" \
  "Old iOS/iPadOS update files" "Finder downloads them again if needed"

# ---------- 3) informational only ----------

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

[ "$CNT" -gt 0 ] || { echo "Nothing worth cleaning. 🎉"; emit RESULT 0 "$DISK_FREE" "$DISK_FREE" 0; exit 0; }
if [ ! -t 0 ] && [ "$YES" -ne 1 ]; then
  echo "To clean, run the script in Terminal (or add --yes for the safe group only)."
  exit 1
fi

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
  local dir="$H/Library/Caches" skip p name n=0
  { [ -d "$dir" ] && [ ! -L "$dir" ]; } || return 0
  skip=$(cache_skip_names)
  while IFS= read -r -d '' p; do
    name=${p##*/}
    # iCloud / system caches not worth touching (resync, downloads in progress)
    cache_keep "$name" && continue
    if [ -n "$skip" ] && printf '%s\n' "$skip" | grep -Fxq -- "$name"; then n=$((n + 1)); continue; fi
    remove_path "$p"
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
  [ "$n" -gt 0 ] && R_MSG="skipped $n folder(s) of running apps"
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
  [ -n "$skipped" ] && R_MSG="running, skipped: $skipped"
  return 0
}

clean_nodemods() {
  local p n=0
  while IFS= read -r p; do
    [ "${p##*/}" = node_modules ] || continue
    [ -L "$p" ] && continue
    [ -f "${p%/node_modules}/package.json" ] || continue
    remove_path "$p"; n=$((n + 1))
    printf 'deleted: %s\n' "$p" >> "$TMP/details"
  done < "$TMP/nm"
  R_MSG="$n project(s)"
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
    printf '  %s⤼%s %10s  %s  %s(skipped: %s)%s\n' "$Y" "$N" "" "$label" "$D" "$R_MSG" "$N"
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
