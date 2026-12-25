# Mac Cleaner

macOS disk cleaner: a bash script that does the work and a small SwiftUI app on top of it.

## Rules

- This tool deletes user files. Never run `--clean`, `--all`, or the app's Clean button on a real home folder to test something. See "Testing".
- Git commits and pull requests carry no Claude attribution: no `Co-Authored-By: Claude` and no "Generated with Claude Code".
- Everything in the repo is in English: UI text, comments, docs and commit messages.
- `README.md` is only for people who use the app: what it does, what stays safe, how to install it. Building, script options and project structure belong in this file.

## Commands

```bash
bash build.sh                      # builds build/Mac Cleaner.app and shows it in Finder
bash -n mac-cleaner.sh             # syntax check
swiftc -typecheck -parse-as-library -target arm64-apple-macos13.0 src/*.swift
./mac-cleaner.sh                   # dry run, deletes nothing
./mac-cleaner.sh --app </dev/null  # what the app sees; without "go" it deletes nothing
```

Building needs only the Xcode Command Line Tools (`xcode-select --install`). `build/` and `*.zip` are ignored by git.

### Script options

| Command | What it does |
| --- | --- |
| `./mac-cleaner.sh` | Shows what could be cleaned; deletes nothing |
| `./mac-cleaner.sh --clean` | Cleans, asking first |
| `./mac-cleaner.sh --clean --yes` | Cleans the safe group without asking, then asks about everything else |
| `./mac-cleaner.sh --all` | Cleans the safe and optional groups without asking and moves installers to the Trash |
| `--days N` | Counts a project as old after N days instead of 30 |

Every cleaning writes a log to `~/Library/Logs/mac-cleaner/`.

### Release

1. Set `CFBundleShortVersionString` in `Info.plist` and raise `CFBundleVersion`. Commit and push.
2. `bash build.sh --release` builds a universal app and `build/Mac-Cleaner-<version>.zip`.
3. `gh release create v<version> build/Mac-Cleaner-<version>.zip --title "Mac Cleaner <version>" --notes-file <file>`

The app is signed ad hoc and not notarized, so the notes must explain "Open Anyway".

`install.sh` finds the newest release through `releases/latest` and downloads `Mac-Cleaner-<version>.zip`. Keep the tag `v<version>` and that file name, or the install command in the README breaks.

## Structure

- `mac-cleaner.sh`: all scanning and deleting. Safety checks belong here, not in the app.
- `src/Cleaner.swift`: runs the script, parses its output, holds all state.
- `src/Views.swift`: the window. `src/App.swift`: entry point and quit handling.
- `icon/`: app icon in all sizes. `build.sh`: builds and signs the app. `install.sh`: installs the latest release from GitHub.

### Script

- Each item has an id and a group: 1 = safe (checked at the start), 2 = optional (unchecked), 3 = the user's own files (unchecked).
- Group 3 only ever goes to the Trash, through `files_to_trash`. `--all` leaves it alone, except installers.
- `look` lists something that only the user can decide about. The script never deletes it.
- `cur_kb <id>` measures an item. It runs once in the scan and again after cleaning, so the freed size is real.
- `start <id>` measures in the background, `take <id> …` waits for the result and lists the item.
- Items with a list to choose from: `list_job <id>` runs `list_<id>` in the background, `list_item` lists the result. The list is in `$TMP/<id>.kb` (KB, tab, path or name); add the id to `LISTS`.
- `run_item <id>` cleans. `EXEC_ORDER` sets the order: Trash first, the user's own files last.
- To add an item, touch `cur_kb` (not for group 3), the `start` and `take` calls, `run_item`, `EXEC_ORDER`, and the icon in `ItemRow.symbol` in `src/Views.swift`.
- `app_dirs` finds the cache folders of browsers (`BROWSERS`) and of all desktop apps built on Chromium. An app counts as open if its process runs or if it has files open in its folder.
- Never judge the age of a user's file by its modification date alone: an unpacked file keeps an old one. Use `added_before`.
- A tool cache inside `~/Library/Caches` needs its own entry in `TOOLS` and `tool_path`. Otherwise "App caches" deletes it even when its own item is unchecked.
- Delete only through `remove_path` and `empty_dir`, which refuse paths outside the home folder, or through the tool's own cleanup command.

### Protocol between script and app (`--app`)

The script prints tab-separated lines; the app ignores everything that does not start with `@`.

| Line | Fields |
| --- | --- |
| `@STATUS` | text |
| `@ITEM` | id, group, KB, title, note |
| `@SUB` | id, KB, path or app name (for the ids in `LISTS`) |
| `@LOOK` | id, KB, title, note, path to open in Finder |
| `@WARN` | `fda` when Full Disk Access is missing |
| `@BUSY` | KB, names of open apps |
| `@INFO` | text |
| `@READY` | scan finished, waiting for the selection |
| `@PLAN` | KB, number of items (not used by the app) |
| `@RUN` | id |
| `@OK` | id, freed KB, message |
| `@SKIP` | id, reason |
| `@RESULT` | cleaned KB, free KB before, free KB after, 1 if files were moved to the Trash |

The app answers on stdin with `item <id>`, `sub <id><TAB><path or name>` and finally `go`. If stdin closes before `go`, the script exits without deleting. Paths that the scan did not offer are ignored. Change both sides together.

## Constraints

- The script must run on `/bin/bash` 3.2: no associative arrays, `mapfile` or `${x,,}`. Use BSD versions of `sed`, `find`, `xargs` and `stat`.
- The app must build with the Command Line Tools alone, for macOS 13. Do not use `@State` or `@Observable`: on newer SDKs they are macros that the Command Line Tools do not include. Keep view state in `Cleaner`.

## Testing

Use a throwaway home folder with fake files:

```bash
env -i HOME=/path/to/fake-home PATH=/usr/bin:/bin:/usr/sbin:/sbin ./copy-of-mac-cleaner.sh --app
```

Changing `HOME` is not enough, because some commands act on the whole system:

- The script adds Homebrew and other tool folders to `PATH`. In the copy, point `/opt/homebrew`, `/usr/local` and `/Applications/Docker.app` to a folder that does not exist, and put stub `brew`, `npm` and `docker` commands in `PATH`.
- `/usr/bin/trash` uses the real Trash. Disable the `has trash` branch in the copy.
- macOS knows no "date added" for files in a temporary folder. Put a stub `mdls` in `PATH` that returns the dates the test needs.
- `pgrep`, `lsappinfo` and `/Applications` show the real Mac. Replace them for screenshots.

Check at least that closing stdin before `go` deletes nothing, that unchecked items stay, that an unlisted `sub` path is refused, and that group 3 lands in the Trash also when the Trash is emptied in the same run.

## Design

Native controls, one blue accent (`Color.brand`), flat colors, light and dark mode. The icon uses the same blue. When the UI changes, update `screenshots/`, with demo data only.
