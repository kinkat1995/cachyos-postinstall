# CachyOS Post-Install Engineer

Moduláris, interaktív (`gum`) CachyOS telepítés utáni rendszerbeállító és csomagtelepítő script külső csomaglistákkal (`packages.txt`, `aur.txt`), UFW tűzfallal (SSH, Tailscale, KDE Connect), SSH hardeninggel, Snapper támogatással, VM-felismeréssel, CUPS + mDNS hálózati nyomtatással, locale-generálással (`en_US`, `hu_HU`, `sr_RS`), KDE Plasma finomhangolással (NumLock be, KWallet ki), `.zshrc` / `.knsv` átvitellel és beépített állapotellenőrzővel.

## Gyors indítás friss CachyOS telepítésen

```bash
sudo pacman -Sy --needed git
git clone https://github.com/<FELHASZNALONEV>/cachyos-postinstall.git
cd cachyos-postinstall
chmod +x cachyos-postinstall.sh
./cachyos-postinstall.sh
```

## Használható kapcsolók

* `./cachyos-postinstall.sh` — Interaktív, kipipálható menü (`Space` vagy `x`: kijelölés, `Enter`: indítás)
* `./cachyos-postinstall.sh --verify` — Csak a Post-Install állapotellenőrző futtatása
* `./cachyos-postinstall.sh --dry-run` — Tesztfutás rendszer-módosítás nélkül
* `./cachyos-postinstall.sh --all` — Felügyelet nélküli teljes futtatás

## Külső csomaglisták

A frissítő ZIP szándékosan **nem** tartalmazza a `packages.txt` és `aur.txt` fájlokat, hogy kicsomagoláskor ne írja felül a saját listáidat. Ha új mappában indítod, helyezd a script mellé a saját `packages.txt` és `aur.txt` fájljaidat (soronként egy csomagnév, `#` kommentek támogatottak).

## `.zshrc` és KDE Plasma profil (`.knsv`) átvitele két gép között

1. **A régi gépen** másold be a konfigurációidat a repó mappájába, majd töltsd fel GitHubra:
   ```bash
   cp ~/.zshrc ~/cachyos-postinstall/zshrc
   konsave -s cachyos-kde && konsave -e cachyos-kde -d ~/cachyos-postinstall -n cachyos-kde
   cd ~/cachyos-postinstall && git add . && git commit -m "Update zshrc and KDE profile" && git push
   ```
2. **Az új gépen** a **14. modul** automatikusan megtalálja és visszatölti a `zshrc` és `.knsv` fájlokat.
