#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
"""Apply an overlay's upper layer, as the tar tools/install.sh wrote, to
the tree it was the upper layer of (no root needed):

    apply-upper.py STAGE UPPER.tar

Whiteouts (character devices 0:0) delete the path in STAGE; every other
entry replaces what STAGE has there (a file or link is removed first, so
nothing is written through an old link). Owners are not applied: the tar
stays the record of them (mktree.py takes owners and modes from it).
Device nodes and FIFOs are left to mktree.py too. Prints what it did.
"""
import os
import shutil
import stat
import sys
import tarfile


def rel_path(name):
    while name.startswith("./"):
        name = name[2:]
    return "" if name == "." else name.strip("/")


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    stage, upper = sys.argv[1:]
    gone = files = 0
    dirs = []
    with tarfile.open(upper) as t:
        for m in t:
            rel = rel_path(m.name)
            if not rel:
                continue
            path = os.path.join(stage, rel)
            if not os.path.realpath(os.path.dirname(path)).startswith(os.path.realpath(stage)):
                raise SystemExit(f"apply-upper: {m.name} leaves {stage}")
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                st = None
            if st is not None and not (m.isdir() and stat.S_ISDIR(st.st_mode)):
                if stat.S_ISDIR(st.st_mode):
                    shutil.rmtree(path)
                else:
                    os.unlink(path)
            if m.ischr() and m.devmajor == 0 and m.devminor == 0:
                gone += 1
                continue
            if m.ischr() or m.isblk() or m.isfifo():
                continue
            if m.isdir():
                os.makedirs(path, exist_ok=True)
                os.chmod(path, 0o755)
                dirs.append((path, m))
            elif m.issym():
                os.symlink(m.linkname, path)
            elif m.islnk():
                os.link(os.path.join(stage, rel_path(m.linkname)), path)
            elif m.isreg():
                with t.extractfile(m) as src, open(path, "wb") as dst:
                    shutil.copyfileobj(src, dst, 1 << 20)
                os.chmod(path, (m.mode & 0o7777) | 0o600)
                os.utime(path, (m.mtime, m.mtime))
                files += 1
            else:
                raise SystemExit(f"apply-upper: {m.name}: unexpected entry type {m.type!r}")
    # Directory modes last (one may be read-only), always with rwx for us.
    for path, m in reversed(dirs):
        os.chmod(path, (m.mode & 0o7777) | 0o700)
        os.utime(path, (m.mtime, m.mtime))
    print(f"apply-upper: {files} files, {len(dirs)} directories, {gone} deletions")


main()
