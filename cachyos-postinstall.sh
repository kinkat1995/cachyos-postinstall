#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# CONFIGURATION & CLI FLAGS
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACMAN_LIST="$SCRIPT_DIR/packages.txt"
AUR_LIST="$SCRIPT_DIR/aur.txt"
LOG_FILE="$HOME/cachyos-postinstall.log"

# Optional defaults for unattended (--all) mode
DOTFILES_REPO=""          # e.g. "https://github.com/username/dotfiles.git"
KONSAVE_PROFILE=""        # e.g. "$SCRIPT_DIR/cachyos-kde.knsv" (leave empty for auto-detect)
SSH_TAILSCALE_ONLY=false  # true = only allow SSH on tailscale0 interface

DRY_RUN=false
RUN_ALL=false
FAILED_PACMAN=()
FAILED_AUR=()

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --all)     RUN_ALL=true ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--all]"
      echo "  --dry-run  Print commands without executing them"
      echo "  --all      Run all standard modules non-interactively"
      exit 0
      ;;
    *) echo "Unknown option: $arg"; exit 1 ;;
  esac
done

# ==============================================================================
# BOOTSTRAP & HELPERS
# ==============================================================================
if [[ $EUID -eq 0 ]]; then
  echo "Hiba: Ne root-ként futtasd a scriptet! Indítsd normál felhasználóként (a sudo jelszót bekéri)."
  exit 1
fi

touch "$LOG_FILE"

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"
}

run_cmd() {
  if [[ "$DRY_RUN" == true ]]; then
    echo "[DRY-RUN] $*"
    log "[DRY-RUN] $*"
    return 0
  else
    log "EXEC: $*"
    "$@"
  fi
}

ask_confirm() {
  local prompt="$1"
  local default_all="${2:-true}"
  if [[ "$RUN_ALL" == true ]]; then
    [[ "$default_all" == true ]] && return 0 || return 1
  fi
  gum confirm -- "$prompt" </dev/tty
}

# Checkbox TUI helper: renders [✓] / [ ] for every item and reads directly from /dev/tty
gum_checklist() {
  local header="$1"
  local height="$2"
  local preselected_csv="$3"
  shift 3
  local items=("$@")

  local args=(
    --no-limit
    --height "$height"
    --cursor="▸ "
    --cursor-prefix="[ ] "
    --selected-prefix="[✓] "
    --unselected-prefix="[ ] "
    --selected.foreground="82"
    --cursor.foreground="212"
    --header="$header"
  )

  if [[ -n "$preselected_csv" ]]; then
    args+=(--selected="$preselected_csv")
  fi

  local out rc=0
  out=$(gum choose "${args[@]}" -- "${items[@]}" </dev/tty) || rc=$?
  if [[ $rc -eq 0 ]]; then
    printf '%s\n' "$out"
    return 0
  elif [[ $rc -eq 1 || $rc -eq 130 ]]; then
    return 0
  else
    echo "Hiba a gum menü futtatásakor (kilépési kód: $rc)." >&2
    return $rc
  fi
}

join_by_comma() {
  local IFS=,
  printf '%s' "$*"
}

read_pkg_file() {
  local file="$1"
  if [[ ! -f "$file" ]]; then
    echo "Hiányzó csomaglista fájl: $file" >&2
    return 1
  fi
  sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$file"
}

if [[ "$DRY_RUN" == false ]]; then
  sudo -v
  while true; do sudo -n true; sleep 60; kill -0 "$$" || exit; done 2>/dev/null &
fi

if ! command -v gum &>/dev/null; then
  echo "Csomagadatbázis frissítése és a 'gum' telepítése..."
  run_cmd sudo pacman -Sy --needed --noconfirm gum
fi

banner() {
  clear || true
  local mode="Interactive"
  [[ "$RUN_ALL" == true ]] && mode="Unattended (--all)"
  [[ "$DRY_RUN" == true ]] && mode="$mode | DRY-RUN"

  gum style \
    --foreground 212 --border-foreground 212 --border double \
    --align center --width 68 --margin "1 2" --padding "1 2" -- \
    "CachyOS Post-Install Engineer" \
    "Mode: $mode | Log: $LOG_FILE"
}

section_header() {
  echo ""
  gum style --foreground 212 --bold -- "=== $1 ==="
}

# ==============================================================================
# MODULES
# ==============================================================================

mod_snapshot() {
  section_header "01. Btrfs Snapshot (Snapper)"
  if command -v snapper &>/dev/null; then
    if ask_confirm "Készüljön előzetes Snapper Btrfs snapshot?" true; then
      run_cmd sudo snapper create -d "Pre-PostInstall $(date '+%Y-%m-%d %H:%M')" || \
        gum style --foreground 214 -- "Snapshot készítése sikertelen (folytatás...)."
    fi
  else
    gum style --foreground 214 -- "Snapper nem található — snapshot kihagyva."
  fi
}

mod_update_mirrors() {
  section_header "02. Rendszer frissítése és mirrorok rangsorolása"
  if command -v cachyos-rate-mirrors &>/dev/null; then
    if ask_confirm "Rangsoroljuk a CachyOS és Arch mirrorokat?" true; then
      run_cmd sudo cachyos-rate-mirrors || gum style --foreground 214 -- "Mirror rangsorolás sikertelen (folytatás...)."
    fi
  fi
  gum style --foreground 86 -- "Rendszer frissítése (pacman -Syu)..."
  run_cmd sudo pacman -Syu --noconfirm
}

mod_install_yay() {
  run_cmd sudo pacman -Sy --needed --noconfirm base-devel git

  if command -v yay &>/dev/null; then
    gum style --foreground 82 -- "A yay már telepítve van."
    return 0
  fi

  gum style --foreground 86 -- "yay telepítése..."
  if ! run_cmd sudo pacman -S --needed --noconfirm yay 2>/dev/null; then
    local tmpdir
    tmpdir=$(mktemp -d)
    run_cmd git clone https://aur.archlinux.org/yay-bin.git "$tmpdir/yay-bin"
    if [[ "$DRY_RUN" == false ]]; then
      (cd "$tmpdir/yay-bin" && makepkg -si --noconfirm)
    fi
    rm -rf "$tmpdir"
  fi
}

mod_pacman_pkgs() {
  section_header "03. Official csomagok telepítése (packages.txt)"
  mapfile -t all_pkgs < <(read_pkg_file "$PACMAN_LIST")
  [[ ${#all_pkgs[@]} -eq 0 ]] && return

  local selected_pkgs=("${all_pkgs[@]}")
  if [[ "$RUN_ALL" == false ]]; then
    local pre_csv raw_choice
    pre_csv=$(join_by_comma "${all_pkgs[@]}")
    raw_choice=$(gum_checklist \
      "Official csomagok (Space vagy x: pipa ki/be | Enter: telepítés):" \
      18 "$pre_csv" "${all_pkgs[@]}")
    if [[ -z "$raw_choice" ]]; then
      gum style --foreground 214 -- "Nincs kiválasztott official csomag."
      return
    fi
    mapfile -t selected_pkgs <<< "$raw_choice"
  fi

  gum style --foreground 86 -- "Csomagadatbázis szinkronizálása és ${#selected_pkgs[@]} official csomag telepítése..."
  run_cmd sudo pacman -Sy --noconfirm

  if ! run_cmd sudo pacman -S --needed --noconfirm "${selected_pkgs[@]}"; then
    gum style --foreground 214 -- "Csoportos telepítés megszakadt — egyenkénti hibatűrő telepítés indítása..."
    for pkg in "${selected_pkgs[@]}"; do
      gum style --foreground 39 -- "-> Official telepítés: $pkg"
      if ! run_cmd sudo pacman -S --needed --noconfirm "$pkg"; then
        gum style --foreground 196 -- "Sikertelen official csomag: $pkg"
        FAILED_PACMAN+=("$pkg")
        log "ERROR: Failed pacman package: $pkg"
      fi
    done
  fi
}

mod_aur_pkgs() {
  section_header "04. yay és AUR csomagok telepítése (aur.txt)"
  mod_install_yay
  mapfile -t all_pkgs < <(read_pkg_file "$AUR_LIST")
  [[ ${#all_pkgs[@]} -eq 0 ]] && return

  local selected_pkgs=("${all_pkgs[@]}")
  if [[ "$RUN_ALL" == false ]]; then
    local pre_csv raw_choice
    pre_csv=$(join_by_comma "${all_pkgs[@]}")
    raw_choice=$(gum_checklist \
      "AUR csomagok (Space vagy x: pipa ki/be | Enter: telepítés):" \
      14 "$pre_csv" "${all_pkgs[@]}")
    if [[ -z "$raw_choice" ]]; then
      gum style --foreground 214 -- "Nincs kiválasztott AUR csomag."
      return
    fi
    mapfile -t selected_pkgs <<< "$raw_choice"
  fi

  gum style --foreground 86 -- "${#selected_pkgs[@]} AUR csomag telepítése (hibatűrő módban)..."
  for pkg in "${selected_pkgs[@]}"; do
    gum style --foreground 39 -- "-> AUR telepítés: $pkg"
    if ! run_cmd yay -S --needed --noconfirm --answerdiff None --answerclean None --answeredit None "$pkg"; then
      gum style --foreground 196 -- "Sikertelen AUR csomag: $pkg"
      FAILED_AUR+=("$pkg")
      log "ERROR: Failed AUR package: $pkg"
    fi
  done
}

mod_ufw() {
  section_header "05. UFW tűzfal beállítása"
  run_cmd sudo pacman -S --needed --noconfirm ufw

  local ts_only="$SSH_TAILSCALE_ONLY"
  if [[ "$RUN_ALL" == false ]]; then
    if gum confirm -- "SSH (22-es port) korlátozása kizárólag a Tailscale interfészre?" </dev/tty; then
      ts_only=true
    else
      ts_only=false
    fi
  fi

  run_cmd sudo ufw --force reset
  run_cmd sudo ufw default deny incoming
  run_cmd sudo ufw default allow outgoing

  if [[ "$ts_only" == true ]]; then
    run_cmd sudo ufw allow in on tailscale0 to any port 22 proto tcp comment "SSH via Tailscale only"
  else
    run_cmd sudo ufw limit 22/tcp comment "SSH (rate-limited)"
  fi

  # KDE Connect
  run_cmd sudo ufw allow 1714:1764/tcp comment "KDE Connect TCP"
  run_cmd sudo ufw allow 1714:1764/udp comment "KDE Connect UDP"

  # Tailscale
  run_cmd sudo ufw allow 41641/udp comment "Tailscale WireGuard"
  run_cmd sudo ufw allow in on tailscale0 comment "Tailscale interface"

  run_cmd sudo ufw --force enable
  run_cmd sudo systemctl enable --now ufw.service
  run_cmd sudo ufw status verbose
}

mod_ssh_hardening() {
  section_header "06. SSH démon biztonsági finomhangolása"
  run_cmd sudo pacman -S --needed --noconfirm openssh
  run_cmd sudo mkdir -p /etc/ssh/sshd_config.d

  local conf="/etc/ssh/sshd_config.d/99-hardening.conf"
  local disable_pw="no"

  if [[ -s "$HOME/.ssh/authorized_keys" ]]; then
    if ask_confirm "SSH kulcs található (~/.ssh/authorized_keys). Jelszavas belépés letiltása?" false; then
      disable_pw="yes"
    fi
  else
    gum style --foreground 214 -- "Nincs ~/.ssh/authorized_keys — a jelszavas SSH belépés engedélyezve marad a kizárás elkerülésére."
  fi

  local content="PermitRootLogin no
MaxAuthTries 3
X11Forwarding no"
  [[ "$disable_pw" == "yes" ]] && content+=$'\nPasswordAuthentication no'

  if [[ "$DRY_RUN" == true ]]; then
    echo "[DRY-RUN] Write to $conf:"
    echo "$content"
  else
    echo "$content" | sudo tee "$conf" >/dev/null
    sudo systemctl reload-or-restart sshd.service || true
  fi
}

mod_services() {
  section_header "07. Szolgáltatások engedélyezése"
  run_cmd sudo pacman -S --needed --noconfirm openssh tailscale pacman-contrib

  run_cmd sudo systemctl enable --now sshd.service
  run_cmd sudo systemctl enable --now tailscaled.service
  run_cmd sudo systemctl enable --now fstrim.timer
  run_cmd sudo systemctl enable --now paccache.timer

  if command -v docker &>/dev/null; then
    run_cmd sudo systemctl enable --now docker.service
    run_cmd sudo usermod -aG docker "$USER"
  fi

  if [[ "$RUN_ALL" == false ]] && gum confirm -- "Tailscale hitelesítés indítása most (tailscale up)?" </dev/tty; then
    run_cmd sudo tailscale up || gum style --foreground 214 -- "Tailscale belépés megszakítva (később futtatható: sudo tailscale up)."
  fi
}

mod_hardware_gaming() {
  section_header "08. Hardveres videógyorsítás és Gaming csomagok"

  if lspci | grep -qi "Intel.*Graphics"; then
    run_cmd sudo pacman -S --needed --noconfirm intel-media-driver libva-utils || true
  fi
  if lspci | grep -qi "AMD/ATI"; then
    run_cmd sudo pacman -S --needed --noconfirm libva-mesa-driver mesa-vdpau libva-utils || true
  fi

  if ask_confirm "Telepíted a cachyos-gaming-meta csomagot (Steam, Wine, Proton, Gamemode)?" false; then
    run_cmd sudo pacman -S --needed --noconfirm cachyos-gaming-meta
  fi
}

mod_firmware() {
  section_header "09. Firmware frissítések (fwupd)"
  run_cmd sudo pacman -S --needed --noconfirm fwupd
  run_cmd sudo fwupdmgr refresh --force || true
  run_cmd sudo fwupdmgr get-updates || true
  if [[ "$RUN_ALL" == false ]] && gum confirm -- "Elérhető firmware frissítések telepítése most?" </dev/tty; then
    run_cmd sudo fwupdmgr update || true
  fi
}

mod_nas_automount() {
  section_header "10. NAS Automount Generátor (SMB/NFS)"
  if [[ "$RUN_ALL" == true ]]; then
    gum style --foreground 214 -- "Interaktív NAS automount kihagyva --all módban."
    return
  fi

  local fstype share mountpoint opts unit_name

  fstype=$(gum choose -- "cifs" "nfs" </dev/tty) || return 0
  share=$(gum input --placeholder "//192.168.1.90/media vagy 192.168.1.90:/export/media" </dev/tty) || return 0
  mountpoint=$(gum input --placeholder "/mnt/nas" </dev/tty) || return 0
  [[ -z "$share" || -z "$mountpoint" ]] && return

  if [[ "$fstype" == "cifs" ]]; then
    run_cmd sudo pacman -S --needed --noconfirm cifs-utils
    local creds
    creds=$(gum input --placeholder "/etc/samba/credentials" --value "$HOME/.smbcredentials" </dev/tty) || return 0
    opts="credentials=$creds,uid=$(id -u),gid=$(id -g),iocharset=utf8,_netdev"
  else
    run_cmd sudo pacman -S --needed --noconfirm nfs-utils
    opts="defaults,_netdev,noatime"
  fi

  unit_name=$(systemd-escape --path "${mountpoint#/}")
  run_cmd sudo mkdir -p "$mountpoint"

  local mount_unit="[Unit]
Description=Mount $share
After=network-online.target

[Mount]
What=$share
Where=$mountpoint
Type=$fstype
Options=$opts

[Install]
WantedBy=multi-user.target"

  local automount_unit="[Unit]
Description=Automount $share

[Automount]
Where=$mountpoint
TimeoutIdleSec=600

[Install]
WantedBy=multi-user.target"

  if [[ "$DRY_RUN" == true ]]; then
    echo "[DRY-RUN] Would create /etc/systemd/system/${unit_name}.{mount,automount}"
  else
    echo "$mount_unit" | sudo tee "/etc/systemd/system/${unit_name}.mount" >/dev/null
    echo "$automount_unit" | sudo tee "/etc/systemd/system/${unit_name}.automount" >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable --now "${unit_name}.automount"
  fi
}

get_knsv_profile_name() {
  local knsv_file="$1"
  local pname=""
  if command -v python3 &>/dev/null; then
    pname=$(python3 -c '
import sys, zipfile
try:
    with zipfile.ZipFile(sys.argv[1]) as z:
        roots = [n.split("/")[0] for n in z.namelist() if "/" in n and n.split("/")[0]]
        print(roots[0] if roots else "")
except Exception:
    pass
' "$knsv_file" 2>/dev/null || true)
  fi
  if [[ -z "$pname" ]]; then
    pname="$(basename "${knsv_file%.knsv}")"
  fi
  printf '%s' "$pname"
}

find_knsv_files() {
  local dir f
  for dir in "$SCRIPT_DIR" "$HOME" "$HOME/Downloads"; do
    [[ -d "$dir" ]] || continue
    for f in "$dir"/*.knsv; do
      [[ -f "$f" ]] && printf '%s\n' "$f"
    done
  done | awk '!seen[$0]++'
}

mod_dotfiles_kde() {
  section_header "11. Dotfiles & KDE Plasma Profil (.knsv import + aktiválás)"
  local repo="$DOTFILES_REPO"

  if [[ -z "$repo" && "$RUN_ALL" == false ]]; then
    repo=$(gum input --placeholder "Git dotfiles repo URL (hagyd üresen a kihagyáshoz)" </dev/tty) || true
  fi

  if [[ -n "$repo" ]]; then
    local tool="chezmoi"
    [[ "$RUN_ALL" == false ]] && tool=$(gum choose -- "chezmoi" "stow" </dev/tty) || true
    if [[ "$tool" == "chezmoi" ]]; then
      run_cmd sudo pacman -S --needed --noconfirm chezmoi
      run_cmd chezmoi init --apply "$repo"
    else
      run_cmd sudo pacman -S --needed --noconfirm stow git
      run_cmd git clone "$repo" "$HOME/.dotfiles"
      gum style --foreground 214 -- "Klónozva: ~/.dotfiles — futtasd benne: stow <csomag>"
    fi
  fi

  # --- Konsave .knsv import & activation ---
  local knsv="$KONSAVE_PROFILE"
  knsv="${knsv/#\~/$HOME}"

  if [[ -z "$knsv" ]]; then
    mapfile -t found_knsv < <(find_knsv_files)
    if [[ "$RUN_ALL" == true ]]; then
      # In unattended mode, auto-pick a .knsv file located inside SCRIPT_DIR if present
      local f
      for f in "${found_knsv[@]}"; do
        if [[ "$(dirname "$f")" == "$SCRIPT_DIR" ]]; then
          knsv="$f"
          break
        fi
      done
    else
      if [[ ${#found_knsv[@]} -gt 0 ]]; then
        local menu_items=("${found_knsv[@]}" "Egyedi .knsv útvonal megadása..." "Kihagyás")
        local kchoice
        kchoice=$(gum choose --header="Talált Konsave profilfájlok (.knsv):" -- "${menu_items[@]}" </dev/tty) || true
        if [[ "$kchoice" == "Egyedi .knsv útvonal megadása..." ]]; then
          knsv=$(gum input --placeholder "Konsave .knsv fájl útvonala (pl. ~/cachyos-kde.knsv)" </dev/tty) || true
        elif [[ "$kchoice" != "Kihagyás" && -n "$kchoice" ]]; then
          knsv="$kchoice"
        fi
      else
        knsv=$(gum input --placeholder "Konsave .knsv fájl útvonala (hagyd üresen a kihagyáshoz)" </dev/tty) || true
      fi
    fi
  fi

  knsv="${knsv/#\~/$HOME}"
  [[ -z "$knsv" ]] && return 0

  if [[ ! -f "$knsv" ]]; then
    gum style --foreground 196 -- "A megadott .knsv fájl nem található: $knsv"
    return 0
  fi

  if ! command -v konsave &>/dev/null; then
    gum style --foreground 86 -- "Konsave telepítése az AUR-ból..."
    mod_install_yay
    run_cmd yay -S --needed --noconfirm --answerdiff None --answerclean None --answeredit None konsave
  fi

  local profile_name
  profile_name=$(get_knsv_profile_name "$knsv")
  gum style --foreground 86 -- "Konsave profil importálása: '$profile_name' ($knsv)..."

  # Remove existing profile with the same name so import never fails due to collision
  if [[ "$DRY_RUN" == false ]] && [[ -d "$HOME/.config/konsave/profiles/$profile_name" ]]; then
    konsave -r "$profile_name" >/dev/null 2>&1 || rm -rf "$HOME/.config/konsave/profiles/$profile_name"
  fi

  run_cmd konsave -i "$knsv"
  gum style --foreground 86 -- "Konsave profil aktiválása: '$profile_name'..."
  run_cmd konsave -a "$profile_name"
  gum style --foreground 82 -- "A '$profile_name' KDE Plasma profil importálva és aktiválva!"

  if [[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]] && systemctl --user is-active --quiet plasma-plasmashell.service 2>/dev/null; then
    if ask_confirm "Újraindítsuk most a Plasma felületet (plasmashell), hogy azonnal betöltődjenek a panelek?" true; then
      run_cmd systemctl --user restart plasma-plasmashell.service
    else
      gum style --foreground 214 -- "Jelentkezz ki és lépj vissza a teljes KDE profil érvényesítéséhez."
    fi
  fi
}

mod_flatpak() {
  section_header "12. Flatpak + Flathub beállítása"
  run_cmd sudo pacman -S --needed --noconfirm flatpak
  run_cmd flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
}

mod_tweaks() {
  section_header "13. Pacman és Shell finomhangolás"
  run_cmd sudo sed -i 's/^#Color/Color/' /etc/pacman.conf
  run_cmd sudo sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf
  if ! grep -q "ILoveCandy" /etc/pacman.conf; then
    run_cmd sudo sed -i '/^Color/a ILoveCandy' /etc/pacman.conf
  fi

  if [[ "$SHELL" != *"zsh"* ]] && command -v zsh &>/dev/null; then
    if ask_confirm "Beállítod a Zsh-t alapértelmezett shellnek?" true; then
      run_cmd chsh -s "$(which zsh)"
    fi
  fi
}

mod_cleanup() {
  section_header "14. Árva csomagok törlése"
  local orphans
  orphans=$(pacman -Qtdq || true)
  if [[ -n "$orphans" ]]; then
    if [[ "$DRY_RUN" == true ]]; then
      echo "[DRY-RUN] sudo pacman -Rns --noconfirm $orphans"
    else
      echo "$orphans" | sudo pacman -Rns --noconfirm -
    fi
  else
    gum style --foreground 82 -- "Nincs árva csomag."
  fi
}

# ==============================================================================
# EXECUTION & SUMMARY
# ==============================================================================
print_summary() {
  echo ""
  if [[ ${#FAILED_PACMAN[@]} -gt 0 || ${#FAILED_AUR[@]} -gt 0 ]]; then
    local msg="A telepítés lefutott, de néhány csomag hibával zárult:"
    [[ ${#FAILED_PACMAN[@]} -gt 0 ]] && msg+=$'\n'"Sikertelen Official: ${FAILED_PACMAN[*]}"
    [[ ${#FAILED_AUR[@]} -gt 0 ]] && msg+=$'\n'"Sikertelen AUR: ${FAILED_AUR[*]}"
    msg+=$'\n'"Részletek a naplóban: $LOG_FILE"

    gum style \
      --foreground 196 --border-foreground 196 --border rounded \
      --width 68 --margin "1 2" --padding "1 2" -- \
      "$msg"
  else
    gum style \
      --foreground 82 --border-foreground 82 --border rounded \
      --align center --width 68 --margin "1 2" --padding "1 2" -- \
      "Post-Install sikeresen lefutott!" \
      "Ajánlott egy újraindítás (reboot) a csoportok és szolgáltatások érvényesítéséhez."
  fi
}

main() {
  banner

  local all_modules=(
    "01. Create Btrfs Snapshot (Snapper)"
    "02. Update System & Rank Mirrors"
    "03. Install Official Packages (packages.txt)"
    "04. Install yay & AUR Packages (aur.txt)"
    "05. Configure UFW (SSH / Tailscale / KDE Connect)"
    "06. SSH Hardening (99-hardening.conf)"
    "07. Enable Services (sshd / tailscaled / fstrim / paccache / docker)"
    "08. Hardware VA-API & Gaming Meta"
    "09. Firmware Updates (fwupd)"
    "10. Setup NAS Automount (SMB/NFS systemd)"
    "11. Dotfiles (chezmoi/stow) & KDE Konsave (.knsv import + aktiválás)"
    "12. Setup Flatpak + Flathub"
    "13. System Tweaks (Pacman & Zsh)"
    "14. Clean Orphaned Packages"
  )

  local default_modules=(
    "01. Create Btrfs Snapshot (Snapper)"
    "02. Update System & Rank Mirrors"
    "03. Install Official Packages (packages.txt)"
    "04. Install yay & AUR Packages (aur.txt)"
    "05. Configure UFW (SSH / Tailscale / KDE Connect)"
    "06. SSH Hardening (99-hardening.conf)"
    "07. Enable Services (sshd / tailscaled / fstrim / paccache / docker)"
  )

  local selected_modules=()
  if [[ "$RUN_ALL" == true ]]; then
    selected_modules=("${all_modules[@]}")
  else
    local pre_csv choices
    pre_csv=$(join_by_comma "${default_modules[@]}")
    choices=$(gum_checklist \
      "Mozgás: ↑/↓ | Kijelölés: Space vagy x | Indítás: Enter" \
      17 "$pre_csv" "${all_modules[@]}")

    if [[ -z "$choices" ]]; then
      gum style --foreground 214 -- "Nincs kiválasztott modul (használd a Space vagy x billentyűt az Enter előtt). Kilépés."
      exit 0
    fi
    mapfile -t selected_modules <<< "$choices"
  fi

  local choice
  for choice in "${selected_modules[@]}"; do
    case "$choice" in
      01.*) mod_snapshot ;;
      02.*) mod_update_mirrors ;;
      03.*) mod_pacman_pkgs ;;
      04.*) mod_aur_pkgs ;;
      05.*) mod_ufw ;;
      06.*) mod_ssh_hardening ;;
      07.*) mod_services ;;
      08.*) mod_hardware_gaming ;;
      09.*) mod_firmware ;;
      10.*) mod_nas_automount ;;
      11.*) mod_dotfiles_kde ;;
      12.*) mod_flatpak ;;
      13.*) mod_tweaks ;;
      14.*) mod_cleanup ;;
    esac
  done

  print_summary
}

main "$@"
