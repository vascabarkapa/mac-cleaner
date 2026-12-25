<p align="center">
  <img src="icon/AppIcon.iconset/icon_128x128@2x.png" width="112" alt="Mac Cleaner icon">
</p>

<h1 align="center">Mac Cleaner</h1>

<p align="center">
  Frees up disk space on a Mac: caches, old downloads, forgotten files, leftovers of deleted apps and developer tools.<br>
  It scans first, shows a checklist, and removes only what you check.
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/2-review-dark.png">
    <img src="screenshots/2-review.png" width="420" alt="Checklist after a scan">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/3-files-dark.png">
    <img src="screenshots/3-files.png" width="420" alt="Your own old files to choose from, and a list of things worth a look">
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

Without it, macOS hides the Trash, the caches of App Store apps, and the size of Mail and Messages attachments from the app. Turn it on in System Settings → Privacy & Security → Full Disk Access. You may have to do this again after an update.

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
2. Uncheck what you want to keep. **Choose** opens an item, so you can pick single files, folders or apps.
3. **Clean** removes what is checked. If you checked anything that is off at the start, the app asks once more.

## What it cleans

**Safe to clean.** Checked at the start and deleted. Apps recreate these when they need them.

| Item | What is in it |
| --- | --- |
| Browser caches | Safari, Chrome, Firefox, Edge, Brave, Arc, Opera and Vivaldi |
| Chat and desktop app caches | Slack, Discord, Teams, Notion, VS Code and other apps built the same way |
| App caches and logs | Everything else in `~/Library/Caches` and `~/Library/Logs` |
| Adobe video cache | Premiere Pro and After Effects |
| Trash | Emptied for good, so uncheck it if you still need something in there |
| Developer caches | Homebrew, npm, pnpm, Gradle, Cargo, Conda, Turborepo, Xcode DerivedData |

**Optional.** Unchecked at the start and deleted. You may have to download or rebuild these.

| Item | What is in it |
| --- | --- |
| Spotify | Cache and songs saved for offline listening |
| Old iOS and iPadOS updates | Update files that Finder downloaded |
| Developer tools | `node_modules` of projects untouched for 30+ days, unused Docker images and build cache, folders in `~/.cache`, Go modules, Xcode DeviceSupport, unavailable simulators |

**Your files.** Unchecked at the start. They move to the Trash, so you can put them back.

| Item | What is in it |
| --- | --- |
| Large files | 500 MB or more, not changed or opened for 6 months; Pictures and Music are left out |
| Old downloads | In Downloads for more than 90 days |
| Installers | `.dmg` and `.pkg` files in Downloads |
| Old screenshots | Screenshots and screen recordings older than 30 days, on the Desktop or in the folder where you save them |
| Data of deleted apps | Library folders of apps when no app from the same maker is installed |

If a folder syncs with iCloud Drive, a file you move to the Trash also disappears from your other devices.

**Worth a look.** The app shows the size and opens the place in Finder, but never deletes these: apps not opened for 6 months, macOS installers, iPhone and iPad backups, Mail and Messages attachments, Xcode Archives.

## What it never touches

- Your own files, unless you choose them
- Photos and music libraries, Mail, Messages and iPhone backups
- Browser bookmarks, passwords, history and cookies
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
| `./mac-cleaner.sh --clean --yes` | Cleans the safe group without asking, then asks about everything else |
| `./mac-cleaner.sh --all` | Cleans the safe and optional groups **without asking** and moves installers to the Trash; your other files stay |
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
