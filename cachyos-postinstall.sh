#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# CONFIGURATION & CLI FLAGS
# ==============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACMAN_LIST="$SCRIPT_DIR/packages.txt"
AUR_LIST="$SCRIPT_DIR/aur.txt"
LOG_FILE="$HOME/cachyos-postinstall.log"

# Default locales to generate in /etc/locale.gen
DEFAULT_LOCALES=(
  "en_US.UTF-8"
  "hu_HU.UTF-8"
  "sr_RS.UTF-8"
  "sr_RS.UTF-8@latin"
)
DEFAULT_SYS_LANG="en_US.UTF-8"

# Optional defaults for unattended (--all) mode
DOTFILES_REPO=""          # e.g. "https://github.com/username/dotfiles.git"
ZSHRC_FILE=""             # e.g. "$SCRIPT_DIR/zshrc" (leave empty for auto-detect)
KONSAVE_PROFILE=""        # e.g. "$SCRIPT_DIR/cachyos-kde.knsv" (leave empty for auto-detect)
SSH_TAILSCALE_ONLY=false  # true = only allow SSH on tailscale0 interface

DRY_RUN=false
RUN_ALL=false
VERIFY_ONLY=false
FAILED_PACMAN=()
FAILED_AUR=()

# Automatic VM detection
VM_TYPE="none"
IS_VM=false
if command -v systemd-detect-virt &>/dev/null; then
  VM_TYPE=$(systemd-detect-virt 2>/dev/null || true)
  [[ -z "$VM_TYPE" ]] && VM_TYPE="none"
  [[ "$VM_TYPE" != "none" ]] && IS_VM=true
fi

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=true ;;
    --all)     RUN_ALL=true ;;
    --verify)  VERIFY_ONLY=true ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--all] [--verify]"
      echo "  --dry-run  Print commands without executing them"
      echo "  --all      Run all standard modules non-interactively"
      echo "  --verify   Run only the post-install system health & status verifier"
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

if [[ "$DRY_RUN" == false && "$VERIFY_ONLY" == false ]]; then
  sudo -v
  while true; do sudo -n true; sleep 60; kill -0 "$$" || exit; done 2>/dev/null &
fi

if ! command -v gum &>/dev/null; then
  if [[ "$VERIFY_ONLY" == false ]]; then
    echo "Csomagadatbázis frissítése és a 'gum' telepítése..."
    run_cmd sudo pacman -Sy --needed --noconfirm gum
  fi
fi

banner() {
  clear || true
  local mode="Interactive"
  [[ "$RUN_ALL" == true ]] && mode="Unattended (--all)"
  [[ "$VERIFY_ONLY" == true ]] && mode="Verify Only (--verify)"
  [[ "$DRY_RUN" == true ]] && mode="$mode | DRY-RUN"

  local env_str="Fizikai gép (Bare Metal)"
  [[ "$IS_VM" == true ]] && env_str="Virtuális gép ($VM_TYPE)"

  if command -v gum &>/dev/null; then
    gum style \
      --foreground 212 --border-foreground 212 --border double \
      --align center --width 70 --margin "1 2" --padding "1 2" -- \
      "CachyOS Post-Install Engineer" \
      "Mód: $mode | Környezet: $env_str" \
      "Napló: $LOG_FILE"
  else
    echo "=== CachyOS Post-Install Engineer ($mode | $env_str) ==="
  fi
}

section_header() {
  echo ""
  if command -v gum &>/dev/null; then
    gum style --foreground 212 --bold -- "=== $1 ==="
  else
    echo "=== $1 ==="
  fi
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
  if [[ ! -f "$PACMAN_LIST" ]]; then
    gum style --foreground 214 -- "Nem található a $PACMAN_LIST fájl — official csomagok kihagyva."
    return 0
  fi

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
  if [[ ! -f "$AUR_LIST" ]]; then
    gum style --foreground 214 -- "Nem található az $AUR_LIST fájl — AUR csomagok kihagyva."
    return 0
  fi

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

  # Preserve mDNS if avahi-daemon is already installed/enabled
  if systemctl is-enabled --quiet avahi-daemon.service 2>/dev/null; then
    run_cmd sudo ufw allow 5353/udp comment "mDNS (Avahi)"
  fi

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

enable_locale_in_gen() {
  local loc="$1"
  local alt="${loc/.UTF-8/}"
  local file="/etc/locale.gen"

  if grep -Eq "^[[:space:]]*(${loc}|${alt})[[:space:]]+UTF-8" "$file" 2>/dev/null; then
    return 0
  fi

  if grep -Eq "^#[[:space:]]*${loc}[[:space:]]+UTF-8" "$file" 2>/dev/null; then
    run_cmd sudo sed -i -E "s|^#[[:space:]]*(${loc}[[:space:]]+UTF-8)|\1|" "$file"
    return 0
  fi

  if [[ "$alt" != "$loc" ]] && grep -Eq "^#[[:space:]]*${alt}[[:space:]]+UTF-8" "$file" 2>/dev/null; then
    run_cmd sudo sed -i -E "s|^#[[:space:]]*(${alt}[[:space:]]+UTF-8)|\1|" "$file"
    return 0
  fi

  if [[ "$DRY_RUN" == true ]]; then
    echo "[DRY-RUN] Append '${loc} UTF-8' to $file"
  else
    echo "${loc} UTF-8" | sudo tee -a "$file" >/dev/null
  fi
}

mod_locales() {
  section_header "08. Rendszer Locale-ok beállítása (hu_HU / sr_RS / en_US)"

  local selected_locales=("${DEFAULT_LOCALES[@]}")
  if [[ "$RUN_ALL" == false ]]; then
    local pre_csv raw_choice
    pre_csv=$(join_by_comma "${DEFAULT_LOCALES[@]}")
    raw_choice=$(gum_checklist \
      "Generálandó locale-ok (Space vagy x: pipa ki/be | Enter: generálás):" \
      10 "$pre_csv" "${DEFAULT_LOCALES[@]}")
    if [[ -z "$raw_choice" ]]; then
      gum style --foreground 214 -- "Nincs kiválasztott locale."
      return 0
    fi
    mapfile -t selected_locales <<< "$raw_choice"
  fi

  local loc
  for loc in "${selected_locales[@]}"; do
    gum style --foreground 39 -- "-> Engedélyezés (/etc/locale.gen): $loc"
    enable_locale_in_gen "$loc"
  done

  gum style --foreground 86 -- "Locale-ok generálása (sudo locale-gen)..."
  run_cmd sudo locale-gen

  if [[ "$RUN_ALL" == true ]]; then
    if [[ ! -f /etc/locale.conf ]]; then
      run_cmd sudo localectl set-locale "LANG=$DEFAULT_SYS_LANG"
    fi
  else
    if ask_confirm "Beállítod az alapértelmezett rendszer nyelvet és formátumot (/etc/locale.conf)?" false; then
      local sys_lang reg_loc
      sys_lang=$(gum choose --header="Válaszd ki az elsődleges rendszer nyelvet (LANG):" -- "${selected_locales[@]}" </dev/tty) || true
      if [[ -n "$sys_lang" ]]; then
        reg_loc=$(gum choose --header="Területi formátumok (dátum, pénznem, mértékegység — LC_TIME/LC_MONETARY/LC_MEASUREMENT):" \
          -- "Ugyanaz mint a LANG ($sys_lang)" "${selected_locales[@]}" </dev/tty) || true
        if [[ -z "$reg_loc" || "$reg_loc" == "Ugyanaz mint a LANG ($sys_lang)" ]]; then
          run_cmd sudo localectl set-locale "LANG=$sys_lang"
        else
          run_cmd sudo localectl set-locale \
            "LANG=$sys_lang" \
            "LC_NUMERIC=$reg_loc" \
            "LC_TIME=$reg_loc" \
            "LC_MONETARY=$reg_loc" \
            "LC_PAPER=$reg_loc" \
            "LC_MEASUREMENT=$reg_loc"
        fi
        gum style --foreground 82 -- "Rendszer locale frissítve (/etc/locale.conf)."
      fi
    fi
  fi

  if [[ "$DRY_RUN" == false ]]; then
    gum style --foreground 82 -- "Elérhető UTF-8 locale-ok (locale -a):"
    locale -a | grep -iE 'utf8|utf-8' || true
  fi
}

mod_vm_tools() {
  section_header "09. Virtuális gép (VM) felismerés és Guest Tools"

  if [[ "$IS_VM" == false ]]; then
    gum style --foreground 82 -- "Fizikai gép (Bare Metal) észlelve — VM guest tools nem szükséges."
    return 0
  fi

  gum style --foreground 86 -- "Virtuális gép észlelve: $VM_TYPE"
  case "$VM_TYPE" in
    kvm|qemu)
      gum style --foreground 39 -- "-> QEMU/KVM Guest Agent és SPICE vágólap/kijelző szinkron telepítése..."
      run_cmd sudo pacman -S --needed --noconfirm qemu-guest-agent spice-vdagent
      run_cmd sudo systemctl enable --now qemu-guest-agent.service
      run_cmd sudo systemctl enable --now spice-vdagentd.service || true
      gum style --foreground 82 -- "QEMU/KVM guest szolgáltatások aktiválva."
      ;;
    oracle)
      gum style --foreground 39 -- "-> VirtualBox Guest Additions telepítése..."
      run_cmd sudo pacman -S --needed --noconfirm virtualbox-guest-utils
      run_cmd sudo systemctl enable --now vboxservice.service
      gum style --foreground 82 -- "VirtualBox guest szolgáltatások aktiválva."
      ;;
    vmware)
      gum style --foreground 39 -- "-> VMware Open-VM-Tools telepítése..."
      run_cmd sudo pacman -S --needed --noconfirm open-vm-tools xf86-video-vmware
      run_cmd sudo systemctl enable --now vmtoolsd.service
      gum style --foreground 82 -- "VMware guest szolgáltatások aktiválva."
      ;;
    *)
      gum style --foreground 214 -- "Ismeretlen vagy konténeres virtualizáció ($VM_TYPE) — automatikus guest tools kihagyva."
      ;;
  esac
}

mod_printing_mdns() {
  section_header "10. Hálózati nyomtatók és .local névfeloldás (CUPS + mDNS)"

  gum style --foreground 86 -- "CUPS, Avahi és nss-mdns telepítése..."
  run_cmd sudo pacman -S --needed --noconfirm cups cups-pdf avahi nss-mdns system-config-printer

  # Configure /etc/nsswitch.conf for .local mDNS resolution
  local nss="/etc/nsswitch.conf"
  if grep -q "mdns_minimal" "$nss" 2>/dev/null; then
    gum style --foreground 82 -- "A .local mDNS feloldás már be van állítva ($nss)."
  else
    gum style --foreground 86 -- "mDNS (.local) névfeloldás hozzáadása: $nss"
    if [[ "$DRY_RUN" == true ]]; then
      echo "[DRY-RUN] Backup $nss and add mdns_minimal [NOTFOUND=return] to hosts: line"
    else
      sudo cp -p "$nss" "${nss}.bak.$(date +%Y%m%d_%H%M%S)"
      if grep -qE '^hosts:.*resolve' "$nss"; then
        sudo sed -i -E 's/^(hosts:.*)(resolve)/\1mdns_minimal [NOTFOUND=return] \2/' "$nss"
      elif grep -qE '^hosts:.*dns' "$nss"; then
        sudo sed -i -E 's/^(hosts:.*)(dns)/\1mdns_minimal [NOTFOUND=return] \2/' "$nss"
      else
        sudo sed -i -E 's/^(hosts:.*)$/\1 mdns_minimal [NOTFOUND=return]/' "$nss"
      fi
    fi
  fi

  run_cmd sudo systemctl enable --now avahi-daemon.service
  run_cmd sudo systemctl enable --now cups.service
  run_cmd sudo usermod -aG lp,sys "$USER" || true

  if command -v ufw &>/dev/null; then
    gum style --foreground 86 -- "UFW 5353/udp (mDNS) port megnyitása..."
    run_cmd sudo ufw allow 5353/udp comment "mDNS (Avahi)"
  fi

  gum style --foreground 82 -- "CUPS (http://localhost:631) és .local mDNS feloldás aktív."
}

mod_kde_tweaks() {
  section_header "11. KDE Plasma finomhangolás (NumLock be / KWallet ki)"

  local kde_opts=(
    "NumLock bekapcsolása induláskor (Plasma + SDDM)"
    "KWallet szolgáltatás kikapcsolása (kwalletrc)"
  )
  local selected_opts=("${kde_opts[@]}")

  if [[ "$RUN_ALL" == false ]]; then
    local pre_csv raw_choice
    pre_csv=$(join_by_comma "${kde_opts[@]}")
    raw_choice=$(gum_checklist \
      "KDE Plasma beállítások (Space vagy x: pipa ki/be | Enter: alkalmazás):" \
      8 "$pre_csv" "${kde_opts[@]}")
    if [[ -z "$raw_choice" ]]; then
      gum style --foreground 214 -- "Nincs kiválasztott KDE beállítás."
      return 0
    fi
    mapfile -t selected_opts <<< "$raw_choice"
  fi

  local kwrite=""
  if command -v kwriteconfig6 &>/dev/null; then
    kwrite="kwriteconfig6"
  elif command -v kwriteconfig5 &>/dev/null; then
    kwrite="kwriteconfig5"
  fi

  local opt
  for opt in "${selected_opts[@]}"; do
    case "$opt" in
      NumLock*)
        gum style --foreground 86 -- "NumLock bekapcsolása Plasma 6-ban és SDDM-ben..."
        if [[ -n "$kwrite" ]]; then
          run_cmd "$kwrite" --file "$HOME/.config/kcminputrc" --group Keyboard --key NumLock 0
        else
          if [[ "$DRY_RUN" == true ]]; then
            echo "[DRY-RUN] Set [Keyboard] NumLock=0 in $HOME/.config/kcminputrc"
          else
            mkdir -p "$HOME/.config"
            python3 -c '
import configparser, os
p = os.path.expanduser("~/.config/kcminputrc")
c = configparser.ConfigParser(interpolation=None)
c.optionxform = str
c.read(p)
if "Keyboard" not in c: c["Keyboard"] = {}
c["Keyboard"]["NumLock"] = "0"
with open(p, "w") as f: c.write(f, space_around_delimiters=False)
'
          fi
        fi

        # Also enable NumLock on SDDM login screen if SDDM is installed
        if command -v sddm &>/dev/null || [[ -d /etc/sddm.conf.d ]]; then
          run_cmd sudo mkdir -p /etc/sddm.conf.d
          if [[ "$DRY_RUN" == true ]]; then
            echo "[DRY-RUN] Write [General] Numlock=on to /etc/sddm.conf.d/10-numlock.conf"
          else
            printf '[General]\nNumlock=on\n' | sudo tee /etc/sddm.conf.d/10-numlock.conf >/dev/null
          fi
        fi
        gum style --foreground 82 -- "NumLock induláskori bekapcsolása beállítva."
        ;;

      KWallet*)
        gum style --foreground 86 -- "KWallet alrendszer kikapcsolása (~/.config/kwalletrc)..."
        if [[ -n "$kwrite" ]]; then
          run_cmd "$kwrite" --file "$HOME/.config/kwalletrc" --group Wallet --key Enabled false
          run_cmd "$kwrite" --file "$HOME/.config/kwalletrc" --group Wallet --key "First Use" false
        else
          if [[ "$DRY_RUN" == true ]]; then
            echo "[DRY-RUN] Set [Wallet] Enabled=false in $HOME/.config/kwalletrc"
          else
            mkdir -p "$HOME/.config"
            python3 -c '
import configparser, os
p = os.path.expanduser("~/.config/kwalletrc")
c = configparser.ConfigParser(interpolation=None)
c.optionxform = str
c.read(p)
if "Wallet" not in c: c["Wallet"] = {}
c["Wallet"]["Enabled"] = "false"
c["Wallet"]["First Use"] = "false"
with open(p, "w") as f: c.write(f, space_around_delimiters=False)
'
          fi
        fi
        if [[ "$DRY_RUN" == false ]]; then
          pkill -x kwalletd6 2>/dev/null || true
          pkill -x kwalletd5 2>/dev/null || true
        fi
        gum style --foreground 82 -- "KWallet kikapcsolva (kijelentkezés/újraindítás után végleg nem indul el)."
        ;;
    esac
  done
}

mod_hardware_gaming() {
  section_header "12. Hardveres videógyorsítás és Gaming csomagok"

  if [[ "$IS_VM" == true ]]; then
    gum style --foreground 214 -- "Virtuális gép ($VM_TYPE) észlelve — fizikai GPU VA-API illesztők kihagyva."
  else
    if lspci | grep -qi "Intel.*Graphics"; then
      run_cmd sudo pacman -S --needed --noconfirm intel-media-driver libva-utils || true
    fi
    if lspci | grep -qi "AMD/ATI"; then
      run_cmd sudo pacman -S --needed --noconfirm libva-mesa-driver mesa-vdpau libva-utils || true
    fi
  fi

  if ask_confirm "Telepíted a cachyos-gaming-meta csomagot (Steam, Wine, Proton, Gamemode)?" false; then
    run_cmd sudo pacman -S --needed --noconfirm cachyos-gaming-meta
  fi
}

mod_firmware() {
  section_header "13. Firmware frissítések (fwupd)"
  if [[ "$IS_VM" == true ]]; then
    gum style --foreground 214 -- "Virtuális gép ($VM_TYPE) észlelve — fwupd firmware frissítés automatikusan kihagyva."
    return 0
  fi

  run_cmd sudo pacman -S --needed --noconfirm fwupd
  run_cmd sudo fwupdmgr refresh --force || true
  run_cmd sudo fwupdmgr get-updates || true
  if [[ "$RUN_ALL" == false ]] && gum confirm -- "Elérhető firmware frissítések telepítése most?" </dev/tty; then
    run_cmd sudo fwupdmgr update || true
  fi
}

mod_nas_automount() {
  section_header "14. NAS Automount Generátor (SMB/NFS)"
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

find_zshrc_files() {
  local candidate
  for candidate in \
    "$SCRIPT_DIR/zshrc" \
    "$SCRIPT_DIR/.zshrc" \
    "$HOME/Downloads/zshrc" \
    "$HOME/Downloads/.zshrc"; do
    [[ -f "$candidate" ]] && printf '%s\n' "$candidate"
  done | awk '!seen[$0]++'
}

import_zshrc_file() {
  local src_zshrc="$1"
  src_zshrc="${src_zshrc/#\~/$HOME}"

  if [[ ! -f "$src_zshrc" ]]; then
    gum style --foreground 196 -- "A megadott .zshrc fájl nem található: $src_zshrc"
    return 0
  fi

  run_cmd sudo pacman -S --needed --noconfirm zsh

  if [[ -f "$HOME/.zshrc" ]] && ! cmp -s "$src_zshrc" "$HOME/.zshrc"; then
    local bak="$HOME/.zshrc.bak.$(date +%Y%m%d_%H%M%S)"
    gum style --foreground 214 -- "Meglévő ~/.zshrc mentése ide: $bak"
    run_cmd cp -p "$HOME/.zshrc" "$bak"
  fi

  gum style --foreground 86 -- ".zshrc importálása: $src_zshrc -> $HOME/.zshrc"
  run_cmd cp "$src_zshrc" "$HOME/.zshrc"

  local extra_zsh_pkgs=()
  grep -q "zsh-autosuggestions" "$src_zshrc" && extra_zsh_pkgs+=("zsh-autosuggestions")
  grep -q "zsh-syntax-highlighting" "$src_zshrc" && extra_zsh_pkgs+=("zsh-syntax-highlighting")
  grep -q "starship" "$src_zshrc" && extra_zsh_pkgs+=("starship")
  grep -q "zoxide" "$src_zshrc" && extra_zsh_pkgs+=("zoxide")
  grep -q "fzf" "$src_zshrc" && extra_zsh_pkgs+=("fzf")

  if [[ ${#extra_zsh_pkgs[@]} -gt 0 ]]; then
    gum style --foreground 86 -- "A .zshrc-ben talált kiegészítők ellenőrzése: ${extra_zsh_pkgs[*]}"
    run_cmd sudo pacman -S --needed --noconfirm "${extra_zsh_pkgs[@]}" || true
  fi

  if grep -q "oh-my-zsh" "$src_zshrc" && [[ ! -d "$HOME/.oh-my-zsh" ]]; then
    if ask_confirm "A .zshrc Oh My Zsh-t használ, ami még nincs telepítve. Telepítsük most (unattended)?" true; then
      run_cmd sh -c 'RUNZSH=no CHSH=no sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"' || true
    fi
  fi

  if [[ "$SHELL" != *"zsh"* ]] && command -v zsh &>/dev/null; then
    if ask_confirm "Beállítod a Zsh-t alapértelmezett shellnek?" true; then
      run_cmd chsh -s "$(which zsh)"
    fi
  fi

  gum style --foreground 82 -- ".zshrc sikeresen átvíve! Új terminál nyitásakor vagy 'exec zsh' paranccsal aktiválódik."
}

mod_dotfiles_kde() {
  section_header "15. Dotfiles, .zshrc & KDE Plasma Profil (.knsv)"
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

  # --- .zshrc import / export ---
  local zsrc="$ZSHRC_FILE"
  zsrc="${zsrc/#\~/$HOME}"

  if [[ -z "$zsrc" ]]; then
    mapfile -t found_zshrc < <(find_zshrc_files)
    if [[ "$RUN_ALL" == true ]]; then
      local f
      for f in "${found_zshrc[@]}"; do
        if [[ "$(dirname "$f")" == "$SCRIPT_DIR" ]]; then
          zsrc="$f"
          break
        fi
      done
    else
      local z_menu_items=()
      [[ ${#found_zshrc[@]} -gt 0 ]] && z_menu_items+=("${found_zshrc[@]}")
      z_menu_items+=(
        "Egyedi .zshrc fájl útvonal megadása..."
        "Jelenlegi ~/.zshrc mentése a repóba (./zshrc)"
        "Kihagyás"
      )
      local zchoice
      zchoice=$(gum choose --header=".zshrc konfiguráció átvitele:" -- "${z_menu_items[@]}" </dev/tty) || true
      if [[ "$zchoice" == "Egyedi .zshrc fájl útvonal megadása..." ]]; then
        zsrc=$(gum input --placeholder "Forrás .zshrc fájl útvonala (pl. ~/Downloads/.zshrc)" </dev/tty) || true
      elif [[ "$zchoice" == "Jelenlegi ~/.zshrc mentése a repóba (./zshrc)" ]]; then
        if [[ -f "$HOME/.zshrc" ]]; then
          run_cmd cp "$HOME/.zshrc" "$SCRIPT_DIR/zshrc"
          gum style --foreground 82 -- "Elmentve ide: $SCRIPT_DIR/zshrc (most már feltölthető GitHubra)."
        else
          gum style --foreground 196 -- "Nem található ~/.zshrc fájl ezen a gépen."
        fi
      elif [[ "$zchoice" != "Kihagyás" && -n "$zchoice" ]]; then
        zsrc="$zchoice"
      fi
    fi
  fi

  [[ -n "$zsrc" ]] && import_zshrc_file "$zsrc"

  # --- Konsave .knsv import & activation ---
  local knsv="$KONSAVE_PROFILE"
  knsv="${knsv/#\~/$HOME}"

  if [[ -z "$knsv" ]]; then
    mapfile -t found_knsv < <(find_knsv_files)
    if [[ "$RUN_ALL" == true ]]; then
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
  section_header "16. Flatpak + Flathub beállítása"
  run_cmd sudo pacman -S --needed --noconfirm flatpak
  run_cmd flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
}

mod_tweaks() {
  section_header "17. Pacman és Shell finomhangolás"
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
  section_header "18. Árva csomagok törlése"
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
# POST-INSTALL VERIFIER (--verify / Module 19)
# ==============================================================================
verify_line() {
  local status="$1"
  local label="$2"
  local detail="$3"
  local color="82"
  case "$status" in
    OK)   color="82"  ;;
    WARN) color="214" ;;
    FAIL) color="196" ;;
    INFO) color="39"  ;;
  esac

  if command -v gum &>/dev/null; then
    local badge
    badge=$(gum style --foreground "$color" --bold -- "$(printf '[%-4s]' "$status")")
    printf '%s %-26s %s\n' "$badge" "$label" "$detail"
  else
    printf '[%-4s] %-26s %s\n' "$status" "$label" "$detail"
  fi
}

check_unit() {
  local unit="$1"
  local label="$2"
  local required="${3:-true}"
  if systemctl is-active --quiet "$unit" 2>/dev/null; then
    verify_line "OK" "$label" "$unit aktív"
  elif systemctl list-unit-files "$unit" 2>/dev/null | grep -q "$unit"; then
    if [[ "$required" == true ]]; then
      verify_line "FAIL" "$label" "$unit telepítve van, de NEM fut"
    else
      verify_line "WARN" "$label" "$unit telepítve van, de inaktív"
    fi
  else
    verify_line "INFO" "$label" "nincs telepítve"
  fi
}

mod_verify() {
  section_header "19. Post-Install állapotellenőrző"

  # 1. Environment / VM
  if [[ "$IS_VM" == true ]]; then
    verify_line "INFO" "Környezet" "Virtuális gép ($VM_TYPE)"
    case "$VM_TYPE" in
      kvm|qemu) check_unit "qemu-guest-agent.service" "QEMU Guest Agent" true ;;
      oracle)   check_unit "vboxservice.service" "VirtualBox Guest" true ;;
      vmware)   check_unit "vmtoolsd.service" "VMware Tools" true ;;
    esac
  else
    verify_line "INFO" "Környezet" "Fizikai gép (Bare Metal)"
  fi

  # 2. Core services
  check_unit "ufw.service" "UFW tűzfal" true
  check_unit "sshd.service" "SSH démon (sshd)" true
  check_unit "tailscaled.service" "Tailscale démon" true
  check_unit "fstrim.timer" "SSD TRIM timer" true
  check_unit "paccache.timer" "Pacman cache timer" true
  check_unit "docker.service" "Docker démon" false
  check_unit "cups.service" "CUPS nyomtatás" false
  check_unit "avahi-daemon.service" "Avahi mDNS (.local)" false

  # 3. Tailscale IP
  if command -v tailscale &>/dev/null; then
    local ts_ip
    ts_ip=$(tailscale ip -4 2>/dev/null | head -n1 || true)
    if [[ -n "$ts_ip" ]]; then
      verify_line "OK" "Tailscale IPv4" "$ts_ip"
    else
      verify_line "WARN" "Tailscale IPv4" "nincs bejelentkezve (futtasd: sudo tailscale up)"
    fi
  fi

  # 4. Docker group membership
  if command -v docker &>/dev/null; then
    if id -nG "$USER" | grep -qw docker; then
      verify_line "OK" "Docker csoport" "$USER tagja (aktív munkamenetben)"
    elif grep -qE "^docker:.*\b${USER}\b" /etc/group 2>/dev/null; then
      verify_line "WARN" "Docker csoport" "hozzáadva (/etc/group) — újraindítás/kijelentkezés szükséges"
    else
      verify_line "FAIL" "Docker csoport" "$USER nincs a docker csoportban"
    fi
  fi

  # 5. mDNS in nsswitch.conf
  if grep -q "mdns_minimal" /etc/nsswitch.conf 2>/dev/null; then
    verify_line "OK" ".local feloldás" "mdns_minimal aktív (/etc/nsswitch.conf)"
  else
    verify_line "INFO" ".local feloldás" "nincs mdns_minimal bejegyzés (/etc/nsswitch.conf)"
  fi

  # 6. Locales
  local avail_loc missing_loc=()
  avail_loc=$(locale -a 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
  for expected in "en_us.utf8" "hu_hu.utf8" "sr_rs.utf8"; do
    echo "$avail_loc" | grep -q "$expected" || missing_loc+=("$expected")
  done
  if [[ ${#missing_loc[@]} -eq 0 ]]; then
    verify_line "OK" "Locale-ok" "en_US, hu_HU, sr_RS elérhető (LANG=${LANG:-nincs})"
  else
    verify_line "WARN" "Locale-ok" "hiányzó: ${missing_loc[*]}"
  fi

  # 7. KDE Plasma NumLock & KWallet
  local nl_val=""
  if [[ -f "$HOME/.config/kcminputrc" ]]; then
    nl_val=$(awk -F= '/^\[Keyboard\]/{f=1;next} /^\[/{f=0} f && /^NumLock=/{print $2;exit}' "$HOME/.config/kcminputrc" || true)
  fi
  if [[ "$nl_val" == "0" ]]; then
    verify_line "OK" "KDE NumLock" "bekapcsolva induláskor (kcminputrc: NumLock=0)"
  else
    verify_line "WARN" "KDE NumLock" "nincs beállítva induláskori bekapcsolásra (érték: ${nl_val:-nincs})"
  fi

  local kw_val=""
  if [[ -f "$HOME/.config/kwalletrc" ]]; then
    kw_val=$(awk -F= '/^\[Wallet\]/{f=1;next} /^\[/{f=0} f && /^Enabled=/{print $2;exit}' "$HOME/.config/kwalletrc" || true)
  fi
  if [[ "$kw_val" == "false" ]]; then
    verify_line "OK" "KDE KWallet" "kikapcsolva (kwalletrc: Enabled=false)"
  else
    verify_line "WARN" "KDE KWallet" "engedélyezve vagy nincs beállítva (érték: ${kw_val:-alapértelmezett})"
  fi

  # 8. Package tools & Snap-pac
  local tools_ok=()
  command -v yay &>/dev/null && tools_ok+=("yay")
  command -v flatpak &>/dev/null && tools_ok+=("flatpak")
  pacman -Q snap-pac &>/dev/null && tools_ok+=("snap-pac")
  if [[ ${#tools_ok[@]} -gt 0 ]]; then
    verify_line "OK" "Csomagkezelő eszközök" "${tools_ok[*]}"
  else
    verify_line "WARN" "Csomagkezelő eszközök" "yay / flatpak / snap-pac nem található"
  fi

  # 9. Hardware VA-API (bare metal only)
  if [[ "$IS_VM" == false ]] && command -v vainfo &>/dev/null; then
    if vainfo &>/dev/null; then
      verify_line "OK" "GPU VA-API" "hardveres videógyorsítás működik"
    else
      verify_line "WARN" "GPU VA-API" "vainfo hiba (ellenőrizd: vainfo)"
    fi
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
      --width 70 --margin "1 2" --padding "1 2" -- \
      "$msg"
  else
    gum style \
      --foreground 82 --border-foreground 82 --border rounded \
      --align center --width 70 --margin "1 2" --padding "1 2" -- \
      "Post-Install sikeresen lefutott!" \
      "Ajánlott egy újraindítás (reboot) a csoportok és szolgáltatások érvényesítéséhez."
  fi
}

main() {
  banner

  if [[ "$VERIFY_ONLY" == true ]]; then
    mod_verify
    exit 0
  fi

  local all_modules=(
    "01. Create Btrfs Snapshot (Snapper)"
    "02. Update System & Rank Mirrors"
    "03. Install Official Packages (packages.txt)"
    "04. Install yay & AUR Packages (aur.txt)"
    "05. Configure UFW (SSH / Tailscale / KDE Connect)"
    "06. SSH Hardening (99-hardening.conf)"
    "07. Enable Services (sshd / tailscaled / fstrim / paccache / docker)"
    "08. Configure Locales (en_US / hu_HU / sr_RS)"
    "09. VM Auto-Detect & Guest Tools"
    "10. Network Printing & .local mDNS (CUPS + Avahi)"
    "11. KDE Plasma Tweaks (NumLock ON / KWallet OFF)"
    "12. Hardware VA-API & Gaming Meta"
    "13. Firmware Updates (fwupd)"
    "14. Setup NAS Automount (SMB/NFS systemd)"
    "15. Dotfiles / .zshrc & KDE Konsave (.knsv import + aktiválás)"
    "16. Setup Flatpak + Flathub"
    "17. System Tweaks (Pacman & Zsh)"
    "18. Clean Orphaned Packages"
    "19. Post-Install Status Verifier"
  )

  local default_modules=(
    "01. Create Btrfs Snapshot (Snapper)"
    "02. Update System & Rank Mirrors"
    "03. Install Official Packages (packages.txt)"
    "04. Install yay & AUR Packages (aur.txt)"
    "05. Configure UFW (SSH / Tailscale / KDE Connect)"
    "06. SSH Hardening (99-hardening.conf)"
    "07. Enable Services (sshd / tailscaled / fstrim / paccache / docker)"
    "08. Configure Locales (en_US / hu_HU / sr_RS)"
    "10. Network Printing & .local mDNS (CUPS + Avahi)"
    "11. KDE Plasma Tweaks (NumLock ON / KWallet OFF)"
    "19. Post-Install Status Verifier"
  )

  # Pre-select VM guest tools automatically when running inside a VM
  if [[ "$IS_VM" == true ]]; then
    default_modules+=("09. VM Auto-Detect & Guest Tools")
  fi

  local selected_modules=()
  if [[ "$RUN_ALL" == true ]]; then
    selected_modules=("${all_modules[@]}")
  else
    local pre_csv choices
    pre_csv=$(join_by_comma "${default_modules[@]}")
    choices=$(gum_checklist \
      "Mozgás: ↑/↓ | Kijelölés: Space vagy x | Indítás: Enter" \
      22 "$pre_csv" "${all_modules[@]}")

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
      08.*) mod_locales ;;
      09.*) mod_vm_tools ;;
      10.*) mod_printing_mdns ;;
      11.*) mod_kde_tweaks ;;
      12.*) mod_hardware_gaming ;;
      13.*) mod_firmware ;;
      14.*) mod_nas_automount ;;
      15.*) mod_dotfiles_kde ;;
      16.*) mod_flatpak ;;
      17.*) mod_tweaks ;;
      18.*) mod_cleanup ;;
      19.*) mod_verify ;;
    esac
  done

  print_summary
}

main "$@"
