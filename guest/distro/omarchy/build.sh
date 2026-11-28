#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# The Omarchy distro image: vendor/build/distro/omarchy.erofs and
# omarchy.ext4 (guest/lib/image.sh), the read-only root that the base
# initramfs mounts under the root overlay: Omarchy (https://omarchy.org) for
# aarch64, which is Arch Linux ARM with Omarchy's package repository, made
# from the package files packages.lock pins (pins.sh), installed by the
# image's own pacman. The kw guest tools and the runtime its init calls
# (/usr/lib/kw/) come from the base's kw layer. The files unkernel adds are
# in rootfs/, at their installed paths (guest/lib/stage.sh: install_tree).
#
#   build.sh         the images (what guest/build.sh distro omarchy runs)
#   build.sh lock    packages.lock again, from the repositories as they are
#                    now (network; then set OMARCHY_VERSION and OMARCHY_EPOCH
#                    in pins.sh)
#
# There is no upstream root tarball, so the build has two steps:
#
# 1. A first tree from the packages the lock marks "boot" (pacman and what
#    it needs to run, OMARCHY_BOOT_PACKAGES), unpacked here with tar, with
#    every package file of the lock in /kw-pkgs and tools/build-init as its
#    init. It boots on the base bundle (guest/tools/vm-run.ts) with a data
#    disk, where the root's changes go (2.5 GiB, more than memory holds),
#    and tools/install.sh has the image's pacman install the whole lock:
#    scriptlets and hooks run as on any Arch system (users and groups, the
#    font, icon, MIME and schema caches, the CA store). The upper layer
#    then leaves as a tar, written to a second, raw disk.
# 2. That tar applied to the first tree (tools/apply-upper.py) is the
#    image's tree; the tar is also the record of every owner and mode
#    (mktree.py's "upstream tarball"). Then what unkernel adds: rootfs/,
#    the user, the README.
#
# So the build needs the base bundle (kernel/build.sh base) and node, and
# fails without them.
#
#   /sbin/init                Arch's link to systemd, as it is: PID 1 (no
#                             kw-init). rootfs/ has the units that do what
#                             the other images' inits do: kw-rc (the kw
#                             layer's rc), kw-net (its DHCP), kw-console
#                             (kwtty login on hvc0, in place of the masked
#                             serial-getty@hvc0), kw-tty (kwtty serve), a
#                             system-shutdown hook for the data disk, and
#                             poweroff, halt and reboot in /usr/local/sbin
#                             for the user (sudo -n systemctl); kw-session:
#                             Omarchy's desktop (uwsm, Hyprland) for the
#                             user on the display, where the host gives the
#                             guest a GPU (/dev/dri/card0). Plymouth's
#                             units are masked, the journal stays in memory
#   /usr/lib/kw-distro        "omarchy"
#   /usr/lib/kw-image         omarchy-<version>-<hash of the tree>
#   user                      the default user of the console and kwtty
#                             sessions (uid 1000, bash, /home/user with
#                             /etc/skel's files: Omarchy's configuration,
#                             and what omarchy-provision-user sets up: the
#                             default theme), made by tools/install.sh, in
#                             wheel, audio, video, input and users; sudo
#                             without a password (/etc/sudoers.d/kw-user)
set -euo pipefail

. "$(dirname "$0")/../../lib/env.sh"   # root, build, guest, dl, base_bundle, fetch_verified
. "$guest/lib/stage.sh"                # install_tree, install_common, install_user, install_readme
. "$guest/lib/image.sh"                # distro_images, distro_out
. "$guest/distro/omarchy/pins.sh"      # OMARCHY_*
umask 022
here="$guest/distro/omarchy"
lock="$here/packages.lock"

repo_args=()
declare -A repo_url
for r in $OMARCHY_REPOS; do
	repo_args+=("$r")
	repo_url[${r%%=*}]=${r#*=}
done

if [ "${1:-}" = lock ]; then
	boot_args=()
	for p in $OMARCHY_BOOT_PACKAGES; do boot_args+=(--boot "$p"); done
	# shellcheck disable=SC2086
	python3 -I "$here/tools/lock.py" --dir "$dl/omarchy-db" "${boot_args[@]}" "${repo_args[@]}" -- $OMARCHY_PACKAGES > "$lock.new"
	{
		echo "# The Omarchy image's packages: REPO FILENAME SHA256 SIZE boot|-"
		echo "# Written by guest/distro/omarchy/build.sh lock (tools/lock.py); do not edit."
		cat "$lock.new"
	} > "$lock"
	rm "$lock.new"
	echo "omarchy: wrote $lock (omarchy $(sed -n 's/^omarchy omarchy-\([0-9][^-]*\)-.*/\1/p' "$lock"), $(date -u +%s -d 'today 00:00'))" >&2
	exit 0
fi

[ -f "$lock" ] || { echo "omarchy: no $lock (build.sh lock)" >&2; exit 1; }
[ -f "$base_bundle" ] && command -v node >/dev/null ||
	{ echo "omarchy: needs $base_bundle (kernel/build.sh base) and node: the image's pacman installs its packages" >&2; exit 1; }
grep -q "^omarchy omarchy-$OMARCHY_VERSION-" "$lock" ||
	{ echo "omarchy: $lock has no omarchy $OMARCHY_VERSION (OMARCHY_VERSION in pins.sh)" >&2; exit 1; }

# --- the packages ---------------------------------------------------------------
pkgs=() boot=()
while read -r repo file sum size first; do
	case $repo in '' | '#'*) continue ;; esac
	[ -n "${repo_url[$repo]:-}" ] || { echo "omarchy: $lock: unknown repository $repo" >&2; exit 1; }
	fetch_verified "${repo_url[$repo]}/$file" "$dl/omarchy-pkgs/$repo/$file" "$sum"
	pkgs+=("$dl/omarchy-pkgs/$repo/$file")
	[ "$first" != boot ] || boot+=("$dl/omarchy-pkgs/$repo/$file")
done < "$lock"
echo "omarchy: ${#pkgs[@]} packages, ${#boot[@]} of them in the first tree"

# --- 1. the first tree, and the install in it -----------------------------------
gen=omarchy-gen
stage="$distro_out/omarchy-root"
chmod -R u+rwX "$stage" 2>/dev/null || true
rm -rf "$stage"
mkdir -p "$stage"
for f in "${boot[@]}"; do
	tar -xf "$f" -C "$stage" --no-same-owner --exclude='.PKGINFO' --exclude='.BUILDINFO' --exclude='.MTREE' --exclude='.INSTALL' --exclude='.CHANGELOG'
done
chmod -R u+rwX "$stage"
echo omarchy > "$stage/usr/lib/kw-distro"
mkdir "$stage/kw-pkgs"
for f in "${pkgs[@]}"; do ln "$f" "$stage/kw-pkgs/" 2>/dev/null || cp "$f" "$stage/kw-pkgs/"; done
strip_header "$here/tools/build-init" > "$stage/usr/local/sbin/kw-init"
strip_header "$here/tools/install.sh" > "$stage/kw-install.sh"
chmod 755 "$stage/usr/local/sbin/kw-init" "$stage/kw-install.sh"
# mktree.py's upstream tarball of this tree: its root only, at the epoch.
tar -cf "$distro_out/$gen.up.tar" --no-recursion --owner=0 --group=0 --numeric-owner --mode=755 \
	--mtime="@$OMARCHY_EPOCH" -C "$stage" .
[ "${KW_OMARCHY_REUSE:-}" = 1 ] && [ -s "$distro_out/$gen.upper.keep.tar" ] ||
(KW_DISTRO_FORMATS=erofs KW_EROFS_COMPRESS=none KW_DISTRO_HINT=0 \
	distro_images "$gen" "$stage" "$distro_out/$gen.up.tar" "omarchy-$OMARCHY_VERSION") >/dev/null

if [ "${KW_OMARCHY_REUSE:-}" = 1 ] && [ -s "$distro_out/$gen.upper.keep.tar" ]; then
# Development: the install's result of an earlier build (KW_OMARCHY_REUSE=1
# keeps it), for changes to what comes after it.
echo "omarchy: KW_OMARCHY_REUSE=1: the packages as an earlier build installed them" >&2
cp --sparse=always "$distro_out/$gen.upper.keep.tar" "$distro_out/$gen.upper.tar"
else
# The data disk (the upper layer; wdb) and the raw disk the tar leaves on
# (wdc), both sparse.
rm -f "$distro_out/$gen.data" "$distro_out/$gen.upper.tar"
truncate -s 8G "$distro_out/$gen.upper.tar"
echo "omarchy: installing ${#pkgs[@]} packages in the image (pacman, in a boot of the first tree)" >&2
node "$guest/tools/vm-run.ts" "$base_bundle" "$distro_out/$gen.erofs" --mem 2048 --timeout "${KW_OMARCHY_TIMEOUT:-7200}" \
	--data "$distro_out/$gen.data" --data-size 8 --disk "$distro_out/$gen.upper.tar" --shell bash \
	"/kw-install.sh /dev/wdc $OMARCHY_EPOCH" ||
	{ echo "omarchy: installing the packages in the image failed" >&2; exit 1; }
[ "${KW_OMARCHY_REUSE:-}" != 1 ] || cp --sparse=always "$distro_out/$gen.upper.tar" "$distro_out/$gen.upper.keep.tar"
fi
rm -f "$distro_out/$gen".{erofs,tar,id,data,up.tar}

# --- 2. the image's tree --------------------------------------------------------
rm -rf "$stage/kw-pkgs" "$stage/kw-install.sh" "$stage/usr/local/sbin/kw-init"
python3 -I "$here/tools/apply-upper.py" "$stage" "$distro_out/$gen.upper.tar"
[ -x "$stage/usr/bin/omarchy" ] && [ -x "$stage/usr/bin/sudo" ] && [ -d "$stage/var/lib/pacman/local" ] ||
	{ echo "omarchy: the installed tree has no omarchy, sudo or pacman database" >&2; exit 1; }

# pacman as Omarchy configures it (its omarchy-apply-pacman): its
# repository first, then its mirror of Arch Linux ARM, for the channel of
# the lock. Without pacman's download sandbox: the kernel has no Landlock,
# and pacman then refuses to fetch anything. The keyring is made on first
# use (rootfs/usr/local/bin/pacman).
templates="$stage/usr/share/omarchy/default/pacman/aarch64"
[ -f "$templates/pacman-$OMARCHY_CHANNEL.conf" ] && [ -f "$templates/mirrorlist-$OMARCHY_CHANNEL" ] &&
	[ "$(grep -cx '\[options\]' "$templates/pacman-$OMARCHY_CHANNEL.conf")" = 1 ] ||
	{ echo "omarchy: no pacman templates for the $OMARCHY_CHANNEL channel in $templates" >&2; exit 1; }
sed 's/^\[options\]$/[options]\n# unkernel: no Landlock in this kernel.\nDisableSandbox/' \
	"$templates/pacman-$OMARCHY_CHANNEL.conf" > "$stage/etc/pacman.conf"
cat "$templates/mirrorlist-$OMARCHY_CHANNEL" > "$stage/etc/pacman.d/mirrorlist"

echo unkernel > "$stage/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tunkernel\n::1\tlocalhost\n' > "$stage/etc/hosts"
install_tree "$here/rootfs" "$stage"
chmod 440 "$stage/etc/sudoers.d/kw-user"
install_common "$stage"
printf '\n%s\n%s\n' '# unkernel: the kw profile files in interactive shells that are not login shells too' \
	'[ -r /usr/lib/kw/shrc ] && . /usr/lib/kw/shrc' >> "$stage/etc/bash.bashrc"

# --- the desktop on this machine ------------------------------------------------
# For new users (/etc/skel) and the image's (made before rootfs/ was there).
# Hyprland's settings for unkernel's display, after Omarchy's
# (rootfs/etc/skel/.config/hypr/kw-unkernel.lua). Omarchy's own toggles for a
# virtual machine (no animations, blur or shadows; opaque windows), which
# its setup applies where it detects one (install/user/hardware/
# vm-no-animations.sh; it does not here). In the shell's settings: no idle
# screensaver or lock (the lock asks for a password the user has none of,
# the screensaver animates a full screen on an emulated CPU), and the bar's
# Agents widget on Claude Code alone (the kw layer has its shim): with every
# provider on, each refresh runs some twenty collectors at once, which keeps
# an emulated CPU busy for minutes while the shell starts.
for h in "$stage/etc/skel" "$stage/home/user"; do
	cp "$stage/etc/skel/.config/hypr/kw-unkernel.lua" "$h/.config/hypr/kw-unkernel.lua" 2>/dev/null || true
	grep -q '^require("hypr.autostart")$' "$h/.config/hypr/hyprland.lua" ||
		{ echo "omarchy: $h/.config/hypr/hyprland.lua is not Omarchy's (no require of hypr.autostart)" >&2; exit 1; }
	printf '\n%s\n%s\n' '-- unkernel: what this display needs, after everything else.' \
		'require("hypr.kw-unkernel")' >> "$h/.config/hypr/hyprland.lua"
	mkdir -p "$h/.local/state/omarchy/toggles/hypr"
	cp "$stage/usr/share/omarchy/default/hypr/toggles/no-animations.lua" \
		"$stage/usr/share/omarchy/default/hypr/toggles/window-opaque.lua" "$h/.local/state/omarchy/toggles/hypr/"
	python3 -I - "$h/.config/omarchy/shell.json" "$stage/usr/share/omarchy/shell/plugins/agents/manifest.json" <<'PY'
import json, sys
p, manifest = sys.argv[1:]
c = json.load(open(p))
c.setdefault("idle", {}).update({"screensaver": 0, "lock": 0})
ids = list(json.load(open(manifest))["barWidget"]["defaults"]["providers"])
agents = [e for section in c.get("bar", {}).get("layout", {}).values() for e in section
          if isinstance(e, dict) and e.get("id") == "omarchy.agents"]
if not agents:
    sys.exit("omarchy: shell.json has no omarchy.agents widget on the bar (Omarchy changed it?)")
for e in agents:
    e["providers"] = {i: {"enabled": i == "claude"} for i in ids}
with open(p, "w") as f:
    json.dump(c, f, indent=2)
    f.write("\n")
PY
done

# --- the user -------------------------------------------------------------------
# tools/install.sh made the account in the image (useradd, then Omarchy's
# own per-user setup); the tar has its files' owner.
grep -q '^user:x:1000:1000:' "$stage/etc/passwd" && [ -d "$stage/home/user/.config/hypr" ] ||
	{ echo "omarchy: the installed tree has no user with Omarchy's configuration" >&2; exit 1; }
install_readme "$stage" omarchy NAME=Omarchy USERLAND="Arch Linux ARM: glibc, GNU coreutils, bash" PKG="pacman -Sy" \
	MIRROR="Omarchy's and Arch Linux ARM's" AUTO=- DISTRO=omarchy REPO=https://github.com/pithings/unkernel

distro_images omarchy "$stage" "$distro_out/$gen.upper.tar" "omarchy-$OMARCHY_VERSION" "${user_owner[@]}"
rm -f "$distro_out/$gen.upper.tar"
