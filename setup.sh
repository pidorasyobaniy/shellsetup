#!/usr/bin/env bash
# eos-super-setup.sh
# All-in-one installer + KDE/Bismuth config for EndeavourOS (Arch-based)
# Author: fixed for proper bash execution
set -euo pipefail
IFS=$'\n\t'

USER_NAME="${SUDO_USER:-${USER}}"
HOME_DIR="$(eval echo ~${USER_NAME})"

info(){ echo -e "\\n\\033[1;34m[INFO]\\033[0m $*\\n"; }
warn(){ echo -e "\\n\\033[1;33m[WARN]\\033[0m $*\\n"; }
err(){ echo -e "\\n\\033[1;31m[ERROR]\\033[0m $*\\n"; exit 1; }

if [ "$(id -u)" -eq 0 ]; then
  warn "Запущено как root — некоторые операции выполняются от имени $USER_NAME (user)."
fi

# -------------------------
# Helper: install pacman package if available, otherwise record for AUR
# -------------------------
PACMAN_PKGS=()
AUR_PKGS=()

pkg_install_try() {
  local pkg="$1"
  if pacman -Si "$pkg" &>/dev/null; then
    PACMAN_PKGS+=("$pkg")
  else
    AUR_PKGS+=("$pkg")
  fi
}

CORE_PACMAN=(
  git base-devel wget curl unzip
  kitty
  zsh bash-completion
  pavucontrol neovim htop btop
  libreoffice-fresh
  torbrowser-launcher tor
  telegram-desktop signal-desktop discord
  flatpak
  ufw
  mesa vulkan-intel intel-media-driver libva libva-intel-driver
  zram-generator
  networkmanager network-manager-applet
  qt5-wayland qt6-wayland
  docker docker-compose-plugin
)

if pacman -Si virtualbox-host-modules-arch &>/dev/null; then
  CORE_PACMAN+=(virtualbox virtualbox-host-modules-arch linux-headers)
else
  CORE_PACMAN+=(virtualbox virtualbox-host-dkms linux-headers)
fi

if pacman -Si brave &>/dev/null; then
  CORE_PACMAN+=(brave)
else
  AUR_PKGS+=("brave-bin")
fi

for p in "${CORE_PACMAN[@]}"; do
  pkg_install_try "$p"
done

AUR_WANTS=(
  passky-desktop-bin
  bismuth
  visual-studio-code-bin
  protonvpn-cli-community
  starship
  lutris
  steam-native
)

for p in "${AUR_WANTS[@]}"; do
  if [[ ! " ${AUR_PKGS[*]} " =~ " ${p} " ]]; then
    AUR_PKGS+=("$p")
  fi
done

info "Обновление системы..."
sudo pacman -Syu --noconfirm || true

if [ "${#PACMAN_PKGS[@]}" -gt 0 ]; then
  info "Устанавливаю пакеты из репозиториев: ${PACMAN_PKGS[*]}"
  sudo pacman -S --noconfirm --needed "${PACMAN_PKGS[@]}" || true
fi

if ! flatpak remote-list | grep -q flathub; then
  info "Добавляю Flathub..."
  sudo flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || true
fi

if ! command -v yay >/dev/null 2>&1; then
  info "Устанавливаю yay (AUR helper)..."
  TMPY=$(mktemp -d)
  git clone https://aur.archlinux.org/yay.git "$TMPY/yay"
  pushd "$TMPY/yay" >/dev/null
  makepkg -si --noconfirm || true
  popd >/dev/null
  rm -rf "$TMPY"
else
  info "yay уже установлен."
fi

if [ "${#AUR_PKGS[@]}" -gt 0 ]; then
  info "Ставлю AUR-пакеты: ${AUR_PKGS[*]}"
  for a in "${AUR_PKGS[@]}"; do
    info "Установка AUR: $a"
    yay -S --noconfirm --needed "$a" || warn "Не удалось собрать/установить AUR пакет: $a — проверь вручную"
  done
fi

info "Включаю NetworkManager, ufw, docker, tor"
sudo systemctl enable --now NetworkManager.service || true
sudo systemctl enable --now ufw.service || true
sudo systemctl enable --now docker.service || true
sudo systemctl enable --now tor.service || true

info "Настройка UFW: deny incoming, allow outgoing, allow ssh"
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow ssh || true
sudo ufw --force enable

# zram-generator config
info "Настройка zram-generator (умеренный размер)..."
sudo mkdir -p /etc/systemd
sudo tee /etc/systemd/zram-generator.conf >/dev/null <<'ZCONF'
[zram0]
zram-size = ram * 0.5
compression-algorithm = lz4
ZCONF

# sysctl performance tweaks
info "Применяю sysctl оптимизации (swappiness, vfs_cache_pressure)..."
sudo tee /etc/sysctl.d/99-performance.conf >/dev/null <<'EOF'
vm.swappiness=10
vm.vfs_cache_pressure=50
EOF

info "Проверяю/устанавливаю доп. библиотеки для Intel iGPU"
sudo pacman -S --noconfirm --needed libva libva-utils libva-intel-driver || true

if id "$USER_NAME" &>/dev/null; then
  info "Добавляю $USER_NAME в группы docker и vboxusers..."
  sudo usermod -aG docker,vboxusers "$USER_NAME" || true
fi

# ZSH + oh-my-zsh + starship
info "Устанавливаю zsh и oh-my-zsh для пользователя $USER_NAME..."
sudo pacman -S --noconfirm --needed zsh || true

if [ ! -d "$HOME_DIR/.oh-my-zsh" ]; then
  su - "$USER_NAME" -c 'export RUNZSH=no; sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended' || true
fi

if ! command -v starship >/dev/null 2>&1; then
  info "Устанавливаю starship..."
  yay -S --noconfirm --needed starship || true
fi

if [ ! -f "$HOME_DIR/.zshrc" ]; then
  info "Создаю базовый .zshrc для $USER_NAME..."
  tee "$HOME_DIR/.zshrc" >/dev/null <<'ZSHRC'
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="robbyrussell"
plugins=(git)
source $ZSH/oh-my-zsh.sh
eval "$(starship init zsh)"
ZSHRC
  chown "$USER_NAME":"$USER_NAME" "$HOME_DIR/.zshrc"
fi

if [ "$(getent passwd "$USER_NAME" | cut -d: -f7)" != "$(which zsh)" ]; then
  info "Сменю shell на zsh для $USER_NAME..."
  sudo chsh -s "$(which zsh)" "$USER_NAME" || true
fi

# Kitty config
info "Создаю конфиг Kitty..."
mkdir -p "$HOME_DIR/.config/kitty"
tee "$HOME_DIR/.config/kitty/kitty.conf" >/dev/null <<'KCONF'
font_family      FiraCode Nerd Font
font_size        12.0
scrollback_lines 10000
cursor            beam
enable_audio_bell no
KCONF
chown -R "$USER_NAME":"$USER_NAME" "$HOME_DIR/.config/kitty"

# Neovim minimal
info "Создаю минимальный конфиг neovim..."
mkdir -p "$HOME_DIR/.config/nvim"
tee "$HOME_DIR/.config/nvim/init.vim" >/dev/null <<'NVIM'
set number
syntax on
set tabstop=4
NVIM
chown -R "$USER_NAME":"$USER_NAME" "$HOME_DIR/.config/nvim"

# ProtonVPN user service
mkdir -p "$HOME_DIR/.config/systemd/user"
tee "$HOME_DIR/.config/systemd/user/protonvpn-autoconnect.service" >/dev/null <<'SVC'
[Unit]
Description=Autoconnect ProtonVPN at login
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/protonvpn-cli connect --sc
RemainAfterExit=yes

[Install]
WantedBy=default.target
SVC
chown -R "$USER_NAME":"$USER_NAME" "$HOME_DIR/.config/systemd"

# KDE + Bismuth configs
su - "$USER_NAME" -c 'kwriteconfig5 --file kdeglobals --group KDE --key ColorScheme "BreezeDark" || true'
su - "$USER_NAME" -c 'kwriteconfig5 --file kdeglobals --group KDE --key widgetStyle "org.kde.breeze" || true'
su - "$USER_NAME" -c 'kwriteconfig5 --file kwinrc --group Compositing --key Enabled true || true'
su - "$USER_NAME" -c 'kwriteconfig5 --file kwinrc --group Compositing --key ScaleAnimations true || true'
su - "$USER_NAME" -c 'kwriteconfig5 --file kwinrc --group Compositing --key AnimationDuration 200 || true'

# Window buttons
su - "$USER_NAME" -c 'kwriteconfig5 --file kdeglobals --group Windows --key activeButtons "O|I|X" || true'
su - "$USER_NAME" -c 'kwriteconfig5 --file kdeglobals --group Windows --key showButtonsByTitlebar true || true'

# Bismuth plugin
su - "$USER_NAME" -c 'kwriteconfig5 --file kwinrc --group Plugins --key bismuthEnabled true || true'

# Autostart enable-bismuth.desktop
mkdir -p "$HOME_DIR/.config/autostart"
tee "$HOME_DIR/.config/autostart/enable-bismuth.desktop" >/dev/null <<'DESK'
[Desktop Entry]
Type=Application
Exec=sh -c 'kwriteconfig5 --file kwinrc --group Plugins --key bismuthEnabled true && qdbus org.kde.KWin /KWin reconfigure'
Hidden=false
NoDisplay=false
X-GNOME-Autostart-enabled=true
Name=Enable Bismuth
DESK
chown "$USER_NAME":"$USER_NAME" "$HOME_DIR/.config/autostart/enable-bismuth.desktop"

# Toggle script
mkdir -p "$HOME_DIR/.local/bin"
TOGGLE_SCRIPT="$HOME_DIR/.local/bin/toggle-bismuth.sh"
tee "$TOGGLE_SCRIPT" >/dev/null <<'TOG'
#!/usr/bin/env bash
# Toggle bismuth plugin on/off
kwriteconfig5 --file kwinrc --group Plugins --key bismuthEnabled "$( ( (awk -F= '/bismuthEnabled/ {print $2}' ~/.config/kwinrc || echo "false") | tr -d " \t\r\n" ) | sed 's/true/false/;t;s/false/true/' )"
qdbus org.kde.KWin /KWin reconfigure
TOG
chmod +x "$TOGGLE_SCRIPT"
chown "$USER_NAME":"$USER_NAME" "$TOGGLE_SCRIPT"

# Autostart toggle-bismuth
tee "$HOME_DIR/.config/autostart/toggle-bismuth.desktop" >/dev/null <<'TGL'
[Desktop Entry]
Type=Application
Exec=$HOME/.local/bin/toggle-bismuth.sh
Hidden=false
NoDisplay=true
X-GNOME-Autostart-enabled=true
Name=Toggle Bismuth
TGL
chown "$USER_NAME":"$USER_NAME" "$HOME_DIR/.config/autostart/toggle-bismuth.desktop"

# Cleanup pacman cache
info "Очистка кэша pacman (сохраняем одну версию пакетов) ..."
sudo paccache -r || true

info "Скрипт завершён. Перезагрузитесь, чтобы изменения применились."
