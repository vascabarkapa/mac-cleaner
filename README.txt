Mac Cleaner
===========

Napravi aplikaciju (jednom):
  1. Otvori Terminal u ovom folderu
  2. bash build.sh
     (ako javi da nema swiftc:  xcode-select --install, pa ponovo)
  3. Prevuci "build/Mac Cleaner.app" u Applications

Korišćenje: otvori aplikaciju → klikni "Očisti" → sačekaj → piše koliko je oslobođeno.

Aplikacija pokreće mac-cleaner.sh --all: briše sve što skripta zna da počisti, bez pitanja.
Nikad ne dira: dokumente, slike, iPhone backupe, Messages, Mail, Xcode Archives,
Docker kontejnere/volume-e, node_modules projekata mijenjanih u zadnjih 30 dana,
keš aplikacija koje su upaljene. Instaleri iz Downloads idu u Kantu.

Savjet: System Settings → Privacy & Security → Full Disk Access → dodaj "Mac Cleaner",
da ne pita za Documents/Downloads i da može da isprazni Kantu.

Skripta radi i sama iz Terminala:
  ./mac-cleaner.sh           pregled, ništa ne briše
  ./mac-cleaner.sh --clean   čišćenje uz pitanja
  ./mac-cleaner.sh --all     sve, bez pitanja
