Mac Cleaner
===========

Build the app (once):
  1. Open Terminal in this folder
  2. bash build.sh
     (if it says there is no swiftc:  xcode-select --install, then try again)
  3. Drag "build/Mac Cleaner.app" to Applications

Usage: open the app → "Scan" → uncheck what you want to keep → "Clean".
Nothing is deleted before you press "Clean".

  Safe to clean   caches, logs, Trash and other leftovers; all checked at the start
  Optional        old node_modules, Docker images, ~/.cache, installers and similar;
                  all unchecked at the start, and the app asks once more before deleting.
                  "Choose" opens the list, so you can pick single projects or folders.

It never touches: documents, photos, iPhone backups, Messages, Mail, Xcode Archives,
Docker containers/volumes, node_modules of projects changed in the last 30 days,
caches of apps that are running. Installers in Downloads go to the Trash.

Tip: System Settings → Privacy & Security → Full Disk Access → add "Mac Cleaner",
so it does not ask for Documents/Downloads and can see and empty the Trash.
Building the app again resets this permission.

The script also works on its own from Terminal:
  ./mac-cleaner.sh           preview, deletes nothing
  ./mac-cleaner.sh --clean   clean, asking first
  ./mac-cleaner.sh --all     everything, without asking

Code: mac-cleaner.sh does the scanning and deleting. src/ is the app; it runs
mac-cleaner.sh --app, shows the items and sends back what is checked.
