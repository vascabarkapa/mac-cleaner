<p align="center">
  <img src="icon/AppIcon.iconset/icon_128x128@2x.png" width="112" alt="Mac Cleaner icon">
</p>

<h1 align="center">Mac Cleaner</h1>

<p align="center">
  Frees up disk space on a Mac. It scans first, shows a checklist, and deletes only what you check.
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/2-review-dark.png">
    <img src="screenshots/2-review.png" width="420" alt="Checklist after a scan">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/3-optional-dark.png">
    <img src="screenshots/3-optional.png" width="420" alt="Optional items, with single projects to choose from">
  </picture>
</p>

## Install

It needs macOS 13 or later and runs on Apple silicon and Intel. Choose one of the two ways.

### With one command

Paste this into Terminal. It downloads the latest release, puts Mac Cleaner in Applications and opens it. Run it again to update.

```bash
curl -fsSL https://raw.githubusercontent.com/vascabarkapa/mac-cleaner/main/install.sh | bash
```

The app opens right away, because macOS only checks apps that were downloaded with a browser. That also means Apple's check is skipped, so read [install.sh](install.sh) first if you want to know what it does.

### With the zip

1. Download `Mac-Cleaner-<version>.zip` from the [latest release](https://github.com/vascabarkapa/mac-cleaner/releases/latest) and unzip it.
2. Drag **Mac Cleaner** to Applications and open it.
3. macOS blocks the first launch, because the app is not notarized by Apple. Close the message, go to System Settings → Privacy & Security, scroll down and click **Open Anyway**.

### Full Disk Access (recommended)

Without it, macOS hides the Trash from the app. Turn it on in System Settings → Privacy & Security → Full Disk Access. You may have to do this again after an update.

### Build it yourself

You need the Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not required.

```bash
git clone https://github.com/vascabarkapa/mac-cleaner.git
cd mac-cleaner
bash build.sh
```

Then drag `build/Mac Cleaner.app` to Applications.

## Use

1. **Scan** looks for things to clean. It does not delete anything.
2. Uncheck what you want to keep. **Choose** opens an item, so you can pick single projects, folders or installers.
3. **Clean** deletes what is checked. If you checked anything optional, the app asks once more.

## What it cleans

| Safe to clean (checked at the start) | Optional (unchecked at the start) |
| --- | --- |
| App caches and logs | `node_modules` of projects untouched for 30+ days |
| Trash | Unused Docker images and build cache |
| Slack, Discord, VS Code and Cursor caches | Folders in `~/.cache`, such as downloaded models |
| Homebrew, npm, pnpm, Gradle, Cargo and Conda caches | Installers in Downloads (`.dmg`, `.pkg`) |
| Turborepo cache | Go modules |
| Xcode DerivedData | Xcode DeviceSupport, unavailable simulators, old iOS updates |

Emptying the Trash is permanent, so uncheck it if you still need something in there. Installers are moved to the Trash, where you can restore them.

## What it never touches

- Documents, photos, music and source code
- Mail, Messages and iPhone backups
- Docker containers and volumes, Xcode Archives
- `node_modules` of projects changed in the last 30 days
- Caches of apps that are open

It works only inside your home folder and refuses to run as root.

## Terminal

The script also works without the app:

| Command | What it does |
| --- | --- |
| `./mac-cleaner.sh` | Shows what could be cleaned; deletes nothing |
| `./mac-cleaner.sh --clean` | Cleans, asking first |
| `./mac-cleaner.sh --clean --yes` | Cleans the safe group without asking, then asks about each optional item |
| `./mac-cleaner.sh --all` | Cleans **everything it finds**, optional items included, without asking |
| `--days N` | Counts a project as old after N days instead of 30 |

Every cleaning writes a log to `~/Library/Logs/mac-cleaner/`.

## Project layout

| Path | Contents |
| --- | --- |
| `mac-cleaner.sh` | All scanning and deleting |
| `src/` | The SwiftUI app; it runs the script and shows the checklist |
| `icon/` | App icon in all sizes |
| `build.sh` | Builds and signs `build/Mac Cleaner.app` |
| `install.sh` | Installs the latest release from GitHub |
