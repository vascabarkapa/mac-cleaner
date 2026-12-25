Mac Cleaner
===========

Build the app (once):
  1. Open Terminal in this folder
  2. bash build.sh
     (if it says there is no swiftc:  xcode-select --install, then try again)
  3. Drag "build/Mac Cleaner.app" to Applications

Usage: open the app → click "Clean" → wait → it shows how much space was freed.

The app runs mac-cleaner.sh --all: it deletes everything the script can clean, without asking.
It never touches: documents, photos, iPhone backups, Messages, Mail, Xcode Archives,
Docker containers/volumes, node_modules of projects changed in the last 30 days,
caches of apps that are running. Installers in Downloads go to the Trash.

Tip: System Settings → Privacy & Security → Full Disk Access → add "Mac Cleaner",
so it does not ask for Documents/Downloads and can empty the Trash.

The script also works on its own from Terminal:
  ./mac-cleaner.sh           preview, deletes nothing
  ./mac-cleaner.sh --clean   clean, asking first
  ./mac-cleaner.sh --all     everything, without asking
