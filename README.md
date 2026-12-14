# CachyOS Post-Install Engineer

Moduláris, interaktív (`gum`) CachyOS telepítés utáni rendszerbeállító és csomagtelepítő script külső csomaglistákkal, UFW tűzfallal (SSH, Tailscale, KDE Connect), SSH hardeninggel és Snapper támogatással.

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
* `./cachyos-postinstall.sh --dry-run` — Tesztfutás rendszer-módosítás nélkül
* `./cachyos-postinstall.sh --all` — Felügyelet nélküli teljes futtatás

## Struktúra

* `cachyos-postinstall.sh` — Fő telepítő és konfiguráló script
* `packages.txt` — Hivatalos Arch / CachyOS csomagok (`pacman`)
* `aur.txt` — AUR csomagok (`yay`)
