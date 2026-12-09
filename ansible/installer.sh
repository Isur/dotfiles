#!/bin/bash
# Keep this script compatible with macOS' bash 3.2.
set -euo pipefail

SYSTEM=""
FAILED=()

if [ "$(uname)" == "Darwin" ]; then
	SYSTEM="Darwin"
elif [ "$(uname -s)" == "Linux" ]; then
	if [ -f /etc/arch-release ]; then
		SYSTEM="Arch"
	fi
fi

if [ -z "$SYSTEM" ]; then
	echo "System not supported. Script will work only on Arch based system or MacOS (Darwin)"
	exit 1
fi

# Install a whole group in one go; if that fails, retry package by package
# so one broken/renamed package does not block the rest. Failures are
# collected and reported at the end.
yay_install() {
	local group="$1"
	shift
	echo "==> [$group] installing $# packages"
	if yay -S --needed --noconfirm "$@"; then
		return 0
	fi
	echo "==> [$group] batch install failed, retrying one by one"
	local package
	for package in "$@"; do
		yay -S --needed --noconfirm "$package" || FAILED+=("$package")
	done
}

BREW_CASKS=""
BREW_FORMULAE=""
EXTERNAL=()

# Snapshot what Homebrew already manages, so those packages are skipped.
load_brew_installed() {
	BREW_CASKS="$(brew list --cask -1 2>/dev/null || true)"
	BREW_FORMULAE="$(brew list --formula -1 2>/dev/null || true)"
}

# Here-string instead of a pipe: with pipefail, `grep -q` exiting early could
# make the pipeline fail even on a match.
in_list() {
	grep -qxF -- "$1" <<<"$2"
}

# Succeeds when every App/Font artifact of the cask already exists on disk,
# i.e. it was installed outside Homebrew (manual download, App Store, ...).
# Casks without App/Font artifacts (pkg installers, binaries) can't be
# detected and are left to brew.
cask_present_outside_brew() {
	local info
	info="$(brew info --json=v2 --cask "$1" 2>/dev/null)" || return 1
	python3 -c '
import json
import os
import sys

found = False
for cask in json.load(sys.stdin)["casks"]:
    for artifact in cask["artifacts"]:
        for kind, directories, exists in (
            ("app", ("/Applications", "~/Applications"), os.path.isdir),
            ("font", ("~/Library/Fonts", "/Library/Fonts"), os.path.isfile),
        ):
            if kind not in artifact:
                continue
            source = artifact[kind][0]
            options = next((value for value in artifact[kind][1:] if isinstance(value, dict)), {})
            target = artifact.get("target") or options.get("target") or os.path.basename(source)
            paths = [target] if os.path.isabs(target) or target.startswith("~/") else []
            paths.extend(os.path.join(directory, os.path.basename(target)) for directory in directories)
            if not any(exists(os.path.expanduser(path)) for path in paths):
                sys.exit(1)
            found = True
sys.exit(0 if found else 1)
' <<<"$info"
}

brew_install() {
	local kind="$1" group="$2"
	shift 2
	local flags=() to_install=() package short
	if [ "$kind" == "cask" ]; then
		flags=(--cask)
	fi

	for package in "$@"; do
		short="${package##*/}"
		if [ "$kind" == "cask" ]; then
			if in_list "$short" "$BREW_CASKS"; then
				continue
			elif cask_present_outside_brew "$package"; then
				echo "==> [$group] $package: already installed outside Homebrew, skipping"
				EXTERNAL+=("$package")
				continue
			fi
		elif in_list "$short" "$BREW_FORMULAE"; then
			continue
		fi
		to_install+=("$package")
	done

	if [ "${#to_install[@]}" -eq 0 ]; then
		echo "==> [$group] all $# packages already installed"
		return 0
	fi

	echo "==> [$group] installing ${#to_install[@]} of $# packages: ${to_install[*]}"
	if brew install ${flags[@]+"${flags[@]}"} "${to_install[@]}"; then
		return 0
	fi
	echo "==> [$group] batch install failed, rechecking before retrying one by one"
	for package in "${to_install[@]}"; do
		# The batch may have installed this package or one of its dependencies.
		load_brew_installed
		short="${package##*/}"
		if [ "$kind" == "cask" ]; then
			if in_list "$short" "$BREW_CASKS"; then
				continue
			elif cask_present_outside_brew "$package"; then
				echo "==> [$group] $package: already installed outside Homebrew, skipping"
				EXTERNAL+=("$package")
				continue
			fi
		elif in_list "$short" "$BREW_FORMULAE"; then
			continue
		fi
		brew install ${flags[@]+"${flags[@]}"} "$package" || FAILED+=("$package")
	done
}

report_failures() {
	local package
	if [ "${#EXTERNAL[@]}" -gt 0 ]; then
		echo
		echo "==> Note: ${#EXTERNAL[@]} cask(s) found installed outside Homebrew (not managed/updated by brew):"
		for package in "${EXTERNAL[@]}"; do
			echo "    - $package"
		done
	fi
	if [ "${#FAILED[@]}" -eq 0 ]; then
		echo "==> All packages installed"
		return 0
	fi
	echo
	echo "==> WARNING: ${#FAILED[@]} package(s) failed to install:"
	for package in "${FAILED[@]}"; do
		echo "    - $package"
	done
	echo
}

if [ "$SYSTEM" == "Arch" ]; then
	if ! command -v yay >/dev/null 2>&1; then
		echo "yay is required on Arch. Run setup.sh first or install yay and rerun this script."
		exit 1
	fi

	# Arch does not support partial upgrades: sync and upgrade before installing.
	echo "==> Upgrading system before installing packages"
	yay -Syu --noconfirm

	driver_system=(
		pipewire
		wireplumber
		nm-connection-editor
		wl-clipboard
		xdg-desktop-portal-hyprland
		xdg-desktop-portal-gtk
		sysstat
		bluez
		bluez-utils
		gvfs
	)

	# Headers for every installed kernel (needed by DKMS modules, e.g. virtualbox-host-dkms).
	for kernel in linux linux-lts linux-zen linux-hardened; do
		if pacman -Q "$kernel" >/dev/null 2>&1; then
			driver_system+=("$kernel-headers")
		fi
	done

	# NVIDIA: auto-detected from PCI; override with DOTFILES_NVIDIA=yes|no.
	nvidia="${DOTFILES_NVIDIA:-auto}"
	if [ "$nvidia" == "auto" ]; then
		nvidia=no
		for dev in /sys/bus/pci/devices/*; do
			# vendor 0x10de = NVIDIA, class 0x03xxxx = display controller
			if [ "$(cat "$dev/vendor" 2>/dev/null)" == "0x10de" ]; then
				case "$(cat "$dev/class" 2>/dev/null)" in
					0x03*) nvidia=yes ;;
				esac
			fi
		done
	fi
	echo "==> NVIDIA GPU support: $nvidia"

	if [ "$nvidia" == "yes" ]; then
		# Open kernel modules (Turing+). Prebuilt modules exist for linux /
		# linux-lts; any other kernel needs nvidia-open-dkms, which conflicts
		# with the prebuilt ones, so then use it for all kernels.
		driver_system+=(nvidia-utils lib32-nvidia-utils nvidia-settings gwe cuda)
		nvidia_modules=()
		nvidia_needs_dkms=false
		for kernel in linux linux-lts linux-zen linux-hardened; do
			if pacman -Q "$kernel" >/dev/null 2>&1; then
				case "$kernel" in
					linux) nvidia_modules+=(nvidia-open) ;;
					linux-lts) nvidia_modules+=(nvidia-open-lts) ;;
					*) nvidia_needs_dkms=true ;;
				esac
			fi
		done
		if [ "$nvidia_needs_dkms" == true ]; then
			driver_system+=(nvidia-open-dkms)
		elif [ "${#nvidia_modules[@]}" -gt 0 ]; then
			driver_system+=("${nvidia_modules[@]}")
		fi
	fi

	# SDDM only when no other display manager is configured (the playbook
	# applies the same rule when enabling it).
	current_dm=""
	if [ -L /etc/systemd/system/display-manager.service ]; then
		current_dm="$(basename "$(readlink /etc/systemd/system/display-manager.service)" .service)"
	fi
	if [ -z "$current_dm" ] || [ "$current_dm" == "sddm" ]; then
		driver_system+=(sddm)
	else
		echo "==> Display manager already set to $current_dm, skipping SDDM"
	fi

	ui_desktop=(
		hyprland
		hyprpicker
		hyprpolkitagent
		hyprsysteminfo
		grim
		slurp
		gtk3
		nwg-look
		adw-gtk-theme
		qt5-wayland
		qt6-wayland
		noto-fonts
		ttf-0xproto-nerd
		ttf-jetbrains-mono-nerd
		maplemono-nf-unhinted
		ttf-hack-nerd
		noctalia-git
	)

	terminal_dev=(
		ghostty
		tmux
		zsh
		neovim
		python-pynvim
		git
		docker
		docker-compose
		docker-buildx
		lazydocker
		virtualbox
		virtualbox-host-dkms
		openvpn
		dbeaver
		postman-bin
		bruno-bin
		tree
		btop
		sshs
		bluetui
		pandoc-cli
		texlive
		luarocks
		tldr
		direnv
		mise
		ansible-lint
	)

	gaming=(
		steam
		lutris
		wine
		vulkan-icd-loader
		lib32-vulkan-icd-loader
		gamemode
		lib32-gamemode
		mangohud
		goverlay
		lact
	)

	applications_utilities=(
		nautilus
		obsidian
		libreoffice-still
		thunderbird
		thunderbird-i18n-pl
		discord
		zen-browser-bin
		brave-bin
		mpv
		spotify-launcher
		ffmpeg
		7zip
		poppler
		imagemagick
		bazecor
		mission-center
		yt-dlp
		nomacs
		obs-studio
		okular
		gedit
		syncthing
		zip
		unzip
		restic
		localsend
		cryptomator
		cryptomator-cli
		caddy
	)

	yay_install "drivers/system" "${driver_system[@]}"
	yay_install "ui/desktop" "${ui_desktop[@]}"
	yay_install "terminal/dev" "${terminal_dev[@]}"
	yay_install "gaming" "${gaming[@]}"
	yay_install "applications/utilities" "${applications_utilities[@]}"

	report_failures
fi

if [ "$SYSTEM" == "Darwin" ]; then
	if ! command -v brew >/dev/null 2>&1; then
		for brew_bin in /opt/homebrew/bin/brew /usr/local/bin/brew; do
			if [ -x "$brew_bin" ]; then
				eval "$("$brew_bin" shellenv)"
				break
			fi
		done
	fi

	if ! command -v brew >/dev/null 2>&1; then
		echo "Homebrew is required on macOS. Install it from https://brew.sh/ and rerun this script."
		exit 1
	fi

	load_brew_installed

	brew_install cask "ui/desktop" \
		raycast \
		font-0xproto-nerd-font \
		font-jetbrains-mono-nerd-font \
		font-maple-mono-nf \
		font-hack-nerd-font \
		font-sf-pro \
		font-symbols-only-nerd-font \
		shottr \
		nikitabobko/tap/aerospace

	brew_install cask "terminal/dev" \
		dbeaver-community \
		postman \
		bruno \
		docker-desktop \
		ghostty \
		claude-code \
		gcloud-cli \
		basictex \
		virtualbox \
		openvpn-connect

	brew_install cask "applications/utilities" \
		brave-browser \
		libreoffice \
		discord \
		spotify \
		bazecor \
		obsidian \
		bitwarden \
		cryptomator \
		localsend \
		obs \
		vlc \
		slack \
		zoom \
		chatgpt \
		balenaetcher \
		rustdesk

	brew_install formula "ui/desktop" \
		FelixKratz/formulae/sketchybar

	brew_install formula "terminal/dev" \
		ansible \
		ansible-lint \
		postgresql@17 \
		git \
		openvpn \
		neovim \
		awscli \
		argocd \
		k9s \
		docker-compose \
		k6 \
		pyenv \
		poetry \
		redis \
		mysql-client \
		libpq \
		sqlcmd \
		bat \
		tree \
		wget \
		nmap \
		zsh-completions \
		zsh \
		btop \
		sshs \
		gnu-tar \
		gnu-sed \
		tmux \
		luarocks \
		direnv \
		mise \
		lazydocker

	brew_install formula "applications/utilities" \
		ffmpeg \
		sevenzip \
		poppler \
		switchaudio-osx \
		terminal-notifier \
		pandoc \
		ncdu \
		unzip \
		resvg \
		imagemagick \
		syncthing \
		caddy

	brew services start sketchybar || FAILED+=("sketchybar (service start)")

	ansible --version | head -n 1
	gtar --version | head -n 1
	report_failures
fi
