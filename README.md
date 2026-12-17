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

- `./cachyos-postinstall.sh` — Interaktív, kipipálható menü (`Space` vagy `x`: kijelölés, `Enter`: indítás)
- `./cachyos-postinstall.sh --verify` — Csak a Post-Install állapotellenőrző futtatása
- `./cachyos-postinstall.sh --dry-run` — Tesztfutás rendszer-módosítás nélkül
- `./cachyos-postinstall.sh --all` — Felügyelet nélküli teljes futtatás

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

## SSH kulcsok és mentett jelszavak átvitele

> **Biztonsági megjegyzés:** A privát SSH-kulcsokat és a KDE Wallet fájlokat **ne töltsd fel GitHubra** (még privát repóba sem). Ezeket közvetlenül a két gép között (`scp`, Tailscale Taildrop vagy pendrive) érdemes átvinni.

### 1. `~/.ssh` mappa (kulcsok, `config`, `known_hosts`)

**Régi gépen** — csomagolás és átküldés:

```bash
tar -czvf ~/ssh-backup.tar.gz -C "$HOME" .ssh

# Átmásolás helyi hálón vagy Tailscale-en:
scp ~/ssh-backup.tar.gz <felhasznalo>@<uj-gep-ip>:~/
# Vagy Taildrop használatával:
# tailscale file cp ~/ssh-backup.tar.gz <uj-gep>:
```

**Új gépen** — kicsomagolás és kötelező jogosultságok beállítása:

```bash
# Taildrop esetén előbb: sudo tailscale file get ~/
tar -xzvf ~/ssh-backup.tar.gz -C "$HOME"
chmod 700 ~/.ssh
chmod 600 ~/.ssh/id_* ~/.ssh/config ~/.ssh/known_hosts 2>/dev/null || true
chmod 644 ~/.ssh/*.pub 2>/dev/null || true

# Ideiglenes archívum törlése (mindkét gépen ajánlott):
rm -f ~/ssh-backup.tar.gz
```

### 2. Mentett SSH / SFTP jelszavak (KDE Wallet — ha használod)

_(Csak akkor szükséges, ha nem tiltottad le a KWallet szolgáltatást a 11. modulban, és Dolphin `sftp://` vagy `ksshaskpass` jelszavakat tárolsz benne.)_

- **Grafikusan (`kwalletmanager`):** A régi gépen _Fájl → Titkosított exportálás_ (`.kwl`), az új gépen _Fájl → Titkosított importálás_, majd kijelentkezés és újbóli belépés.
- **Terminálból (azonos bejelentkezési jelszó esetén):**
  ```bash
  # Régi gépen:
  tar -czvf ~/kwallet-backup.tar.gz -C "$HOME" --ignore-failed-read .local/share/kwalletd .config/kwalletrc

  # Új gépen (kicsomagolás után kijelentkezés/belépés szükséges):
  tar -xzvf ~/kwallet-backup.tar.gz -C "$HOME"
  rm -f ~/kwallet-backup.tar.gz
  ```
