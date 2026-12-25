<p align="center">
  <img src="icon/AppIcon.iconset/icon_128x128@2x.png" width="112" alt="Mac Cleaner icon">
</p>

<h1 align="center">Mac Cleaner</h1>

<p align="center">
  <b>Get your disk space back. You decide what goes.</b><br>
  Mac Cleaner finds caches, forgotten downloads and leftovers of deleted apps,<br>
  shows them in a clear checklist, and removes only what you check.
</p>

<p align="center">
  <a href="https://github.com/vascabarkapa/mac-cleaner/releases/latest"><b>Download for free</b></a><br>
  <sub>macOS 13 or later · Apple silicon and Intel</sub>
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

## Why Mac Cleaner

- **You see everything first.** The scan deletes nothing. You get a list with sizes and choose from it.
- **Safe from the start.** Only things that apps recreate, and the Trash, are checked for you. Everything else is off until you turn it on.
- **Your files can come back.** Old downloads, large files and screenshots move to the Trash instead of being deleted.
- **No ads, no account, no tracking.**

## What it finds

| | Checked for you | What happens |
| --- | :---: | --- |
| **Browser caches** from Safari, Chrome, Firefox, Edge, Brave, Arc, Opera and Vivaldi | ✓ | Deleted |
| **App caches and logs**, including Slack, Discord, Teams, Notion and Adobe video apps | ✓ | Deleted |
| **The Trash** | ✓ | Emptied for good |
| **Developer caches** from Homebrew, npm, Xcode and others | ✓ | Deleted |
| **Spotify** cache and offline songs | | Deleted |
| **Old iPhone and iPad updates** | | Deleted |
| **Larger developer leftovers**, such as unused Docker images and packages of old projects | | Deleted |
| **Large files** you have not opened for 6 months | | Moved to the Trash |
| **Old downloads and installers** | | Moved to the Trash |
| **Old screenshots** and screen recordings | | Moved to the Trash |
| **Data of deleted apps** | | Moved to the Trash |

It also points out apps you have not opened for 6 months, macOS installers, iPhone backups, and attachments in Mail and Messages. You see how much space they take and decide yourself; Mac Cleaner never deletes them.

## What stays safe

- Photos and music libraries, Mail, Messages and iPhone backups
- Browser bookmarks, passwords, history and cookies
- Chats and settings of your apps
- Apps that are open: their caches are skipped
- Your own files, unless you choose them

## How it works

1. Click **Scan**.
2. Look through the list. Uncheck what you want to keep, or click **Choose** to pick single files and apps.
3. Click **Clean**. If you checked anything that was off, Mac Cleaner asks once more.

## Install

### The quick way

Open Terminal, paste this and press Return. Mac Cleaner lands in Applications and opens. Run it again whenever you want to update.

```bash
curl -fsSL https://raw.githubusercontent.com/vascabarkapa/mac-cleaner/main/install.sh | bash
```

### With a download

1. Download the zip from the [latest release](https://github.com/vascabarkapa/mac-cleaner/releases/latest) and unzip it.
2. Drag **Mac Cleaner** to Applications and open it.
3. macOS blocks the first launch. Close the message, go to System Settings → Privacy & Security, scroll down and click **Open Anyway**.

### Let it see everything

Turn on Mac Cleaner in System Settings → Privacy & Security → **Full Disk Access**. Without it, macOS hides the Trash and the caches of App Store apps. You may have to turn it on again after an update.

## Questions

**Why does macOS block the first launch?**<br>
Mac Cleaner is not notarized, which means Apple has not checked it. macOS warns about every such app that you download with a browser. The Terminal command does not trigger the warning, but Apple has not checked that copy either.

**Can I undo a cleaning?**<br>
What moved to the Trash can be put back until you empty it. Caches and everything else marked "Deleted" are gone, but apps create new caches as you use them.

**Do my files also disappear from iCloud?**<br>
If a folder syncs with iCloud Drive, a file you move to the Trash also disappears from your other devices. Put it back from the Trash and it returns.

**Why is an app missing from the list?**<br>
Open apps are left out. Quit the app and scan again.

**Why does the free space not change right away?**<br>
macOS can take a few minutes to show it. Files in the Trash take up space until you empty it.

**Where can I see what was removed?**<br>
Every cleaning leaves a log in the `Library/Logs/mac-cleaner` folder in your home folder.
