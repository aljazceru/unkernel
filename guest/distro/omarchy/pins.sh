# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# Pinned inputs of the Omarchy image (build.sh), sourced. Omarchy
# (https://omarchy.org) on aarch64 is Arch Linux ARM plus Omarchy's own
# package repository; neither publishes a root file system tarball that
# stays put, so the image is made from packages: packages.lock names every
# package file with its SHA-256, written by `build.sh lock` from the
# repositories below as they are that day (rolling: a mirror drops a file
# once a newer build replaces it; vendor/downloads keeps what a build
# fetched, and a new lock moves the image on).
#
# OMARCHY_VERSION is the omarchy package's version in the lock (build.sh
# checks), OMARCHY_EPOCH the day of the lock (the time of every file the
# build makes), OMARCHY_CHANNEL Omarchy's release channel (stable, rc,
# edge), which names its repository and its mirror of Arch Linux ARM
# (omarchy's default/pacman/aarch64/).
OMARCHY_VERSION=4.6.0rc1
OMARCHY_EPOCH=1795824000
OMARCHY_CHANNEL=rc
OMARCHY_ARM_MIRROR=https://arm-rc-mirror.omarchy.org/aarch64
# pacman's search order: Omarchy first, as in its pacman.conf.
OMARCHY_REPOS="
omarchy=https://pkgs.omarchy.org/$OMARCHY_CHANNEL/aarch64
core=$OMARCHY_ARM_MIRROR/core
extra=$OMARCHY_ARM_MIRROR/extra
alarm=$OMARCHY_ARM_MIRROR/alarm
"
# What the image has (with everything these depend on): Omarchy's default
# set (its install/omarchy-base.packages and omarchy-aarch64.packages)
# without the large applications (browsers, LibreOffice, Obsidian, Docker
# and Podman, the media and AI tools, the input methods), what needs
# hardware this machine has not (printing, Bluetooth, Thunderbolt, monitor
# control, the firewall) and the build tools; pacman installs those in the
# running system. Leaving out more breaks the desktop in quiet ways: its
# shell and scripts call these programs without checking (the wallpaper is
# only drawn once ImageMagick has measured it). archlinuxarm-keyring: the
# keys pacman checks Arch Linux ARM's packages with (Omarchy's setup adds it).
OMARCHY_PACKAGES="base sudo omarchy archlinuxarm-keyring
adwaita-cursors alsa-utils bash-completion bat brightnessctl btop dosfstools
exfatprogs expac eza fakeroot fastfetch fd fontconfig foot fzf ghostscript
git gnome-keyring gnome-themes-extra grim gum hyprland hyprland-guiutils
hyprpicker hyprsunset imagemagick inetutils inotify-tools inxi
networkmanager jq lazygit less libsecret libvips libyaml man-db noto-fonts
noto-fonts-emoji nvim omacalc omacut omaview omawrite omarchy-nvim
omarchy-hyprland-titlebars omarchy-themes-intros pacman-contrib pamixer
plocate plymouth qt6-base qt6-declarative qt6-multimedia qt6-svg qt6-wayland
qrencode qt6-imageformats quickshell ripgrep rtkit seatd slurp socat
starship terminus-font tldr tree-sitter-cli tmux
ttf-jetbrains-mono-nerd-basic tzupdate udisks2 unzip usage uwsm vi whois
wireplumber wl-clipboard wtype woff2-font-awesome xdg-desktop-portal-gtk
xdg-desktop-portal-hyprland xdg-terminal-exec xdg-user-dirs xorg-xrandr zbar
zoxide pipewire-jack gst-plugin-pipewire"
# What build.sh unpacks itself, so that the image's own pacman can install
# the whole set in a boot of that tree (build.sh): pacman and the programs
# the install script runs.
OMARCHY_BOOT_PACKAGES="pacman bash coreutils tar findutils sed grep gawk util-linux gzip"
