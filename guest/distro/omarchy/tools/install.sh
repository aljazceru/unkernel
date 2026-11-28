#!/usr/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
# Runs in the Omarchy build's first image (build.sh, through
# guest/tools/vm-run.ts) as root: the image's own pacman installs every
# package of the lock from /kw-pkgs, scriptlets and hooks included, and what
# that left in the root overlay's upper layer (on the data disk) goes out as
# a tar written straight to the block device $1, with the time $2 for
# everything newer (a rebuild then gives the same tree).
#
#   install.sh OUT-DEVICE EPOCH

set -euo pipefail
out=$1 epoch=$2
read -r name < /usr/lib/kw-distro
u=/data/distros/$name/upper
[ -d "$u" ] || { echo "install: the root's upper layer is not on a data disk ($u)" >&2; exit 1; }
[ -b "$out" ] || { echo "install: $out is not a block device" >&2; exit 1; }

# No package of the first tree is in pacman's database: every file is
# installed over (--overwrite). Signatures: the lock's SHA-256, checked by
# the host, stands for them (no keyring here; package files given by path
# are not checked).
# A configuration of its own: the packaged one names repositories (no
# databases here) and the download user alpm, which exists only once
# systemd's package has run its hook.
mkdir -p /var/lib/pacman/local
# omarchy-settings' scriptlet wants /run/lock as systemd keeps it (the kw
# layer's rc makes it sticky and writable for all, as sysvinit did).
chmod 755 /run/lock
printf '%s\n' '[options]' 'Architecture = auto' 'SigLevel = Never' 'LocalFileSigLevel = Never' > /tmp/kw-pacman.conf
log=/tmp/kw-pacman.log
if ! pacman --config /tmp/kw-pacman.conf -U --noconfirm --noprogressbar --overwrite '*' /kw-pkgs/*.pkg.tar.* > $log 2>&1; then
	tail -n 60 $log >&2
	exit 1
fi
grep -B8 -E '^error:' $log >&2 || true

# Directories of the first tree were made by the host's tar, as its user and
# with its modes for some: every directory gets the owner and mode its
# packages record (their mtree), which also puts the changed ones in the
# upper layer.
python3 -I - <<'PY'
import glob, gzip, os
want = {}
for f in glob.glob("/var/lib/pacman/local/*/mtree"):
    d = {}
    for line in gzip.open(f, "rt", encoding="utf-8", errors="surrogateescape"):
        w = line.split()
        if not w or w[0].startswith("#"):
            continue
        kv = dict(x.split("=", 1) for x in w[1:] if "=" in x)
        if w[0] == "/set":
            d.update(kv)
            continue
        kv = {**d, **kv}
        if kv.get("type") != "dir" or w[0].startswith("./."):
            continue
        path = w[0][1:].encode().decode("unicode_escape") if "\\" in w[0] else w[0][1:]
        want[path] = (int(kv.get("uid", 0)), int(kv.get("gid", 0)), int(kv.get("mode", "755"), 8))
n = 0
for path, (uid, gid, mode) in sorted(want.items()):
    try:
        st = os.lstat(path)
    except OSError:
        continue
    if not os.path.isdir(path) or os.path.islink(path):
        continue
    if (st.st_uid, st.st_gid) != (uid, gid):
        os.chown(path, uid, gid); n += 1
    if st.st_mode & 0o7777 != mode:
        os.chmod(path, mode); n += 1
print(f"install: {n} directory owners and modes set from the packages' records")
PY

# The image's user (kwtty's default: "user", uid and gid 1000), made here so
# that useradd copies /etc/skel (Omarchy's configuration) and Omarchy's own
# per-user setup runs as on an installed system: the default theme, the
# application launchers, the XDG directories. No password: only root, sudo
# and kwtty start its sessions.
useradd -m -u 1000 -U -s /usr/bin/bash -G wheel,audio,video,input,users user
chmod 700 /home/user
if ! su - user -c 'OMARCHY_SETUP_CONTEXT=iso-chroot omarchy-provision-user --first-install' > /tmp/kw-provision.log 2>&1; then
	tail -n 40 /tmp/kw-provision.log >&2
	echo "install: omarchy-provision-user failed" >&2
	exit 1
fi
rm -rf /home/user/.cache /home/user/.bash_history

cd "$u"
tar -cf "$out" --numeric-owner --sort=name --mtime="@$epoch" --clamp-mtime \
	--exclude=./kw-pkgs --exclude=./kw-install.sh --exclude='./var/log/*' \
	--exclude=./var/cache/ldconfig/aux-cache --exclude=./etc/machine-id \
	--exclude='./var/cache/pacman/pkg/*' --exclude='./root/.*' --exclude='./tmp/*' .
sync
