#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 Pooya Parsa <pooya@pi0.io>
"""The package lock of the Omarchy image: the packages named on the command
line with everything they depend on, resolved against the repository
databases as they are now, one line per package file:

    REPO FILENAME SHA256 SIZE boot|-

    lock.py --dir CACHE [--skip NAME]... [--boot NAME]... REPO=URL... -- PACKAGE...

REPO=URL in pacman's search order (the first repository that has a name
wins, as in pacman.conf); URL is the directory with REPO.db. The databases
are fetched into CACHE. A dependency is met by a package of that name, else
by one that provides it: one already chosen, else the first in repository
order. Version constraints are not checked (the repositories are consistent
at any one time). --skip leaves a package out although something depends on
it (what the image cannot use: a kernel, firmware). --boot names packages
of the set whose own closure is marked "boot": what build.sh unpacks itself
so that the image's pacman can install everything. The lock goes to stdout,
sorted by package name; a summary to stderr.
"""
import io
import os
import re
import sys
import tarfile
import urllib.request


def fetch(url, path):
    req = urllib.request.Request(url, headers={"User-Agent": "unkernel-build"})
    with urllib.request.urlopen(req) as r, open(path + ".part", "wb") as f:
        f.write(r.read())
    os.replace(path + ".part", path)


def parse_db(path):
    """{name: fields} of a pacman sync database (a tar of NAME-VER/desc)."""
    dirs = {}   # NAME-VER -> fields; older databases keep the dependencies in NAME-VER/depends
    with tarfile.open(path) as t:
        for m in t:
            if not m.isfile() or os.path.basename(m.name) not in ("desc", "depends"):
                continue
            fields, key = dirs.setdefault(os.path.dirname(m.name), {}), None
            for line in io.TextIOWrapper(t.extractfile(m), encoding="utf-8"):
                line = line.rstrip("\n")
                if line.startswith("%") and line.endswith("%"):
                    key = line[1:-1]
                    fields[key] = []
                elif line and key:
                    fields[key].append(line)
    return {f["NAME"][0]: f for f in dirs.values()}


def base(dep):
    return re.split(r"[<>=]", dep, maxsplit=1)[0]


def main():
    args = sys.argv[1:]
    cache, skip, repos, boot = None, set(), [], []
    while args and args[0] != "--":
        a = args.pop(0)
        if a == "--dir":
            cache = args.pop(0)
        elif a == "--skip":
            skip.add(args.pop(0))
        elif a == "--boot":
            boot.append(args.pop(0))
        elif "=" in a:
            repos.append(tuple(a.split("=", 1)))
        else:
            raise SystemExit(__doc__)
    wanted = args[1:]
    if not cache or not repos or not wanted:
        raise SystemExit(__doc__)
    os.makedirs(cache, exist_ok=True)

    dbs = []
    for name, url in repos:
        path = os.path.join(cache, f"{name}.db")
        fetch(f"{url}/{name}.db", path)
        dbs.append((name, parse_db(path)))

    def by_name(n):
        for repo, db in dbs:
            if n in db:
                return repo, db[n]
        return None

    providers = {}   # provided name -> [(repo, fields)] in repository order
    for repo, db in dbs:
        for f in db.values():
            if by_name(f["NAME"][0])[1] is not f:
                continue   # shadowed by an earlier repository
            for p in f.get("PROVIDES", []):
                providers.setdefault(base(p), []).append((repo, f))

    def resolve(names):
        chosen = {}      # name -> (repo, fields)
        provided = set()
        queue = list(names)
        missing = []
        while queue:
            dep = base(queue.pop(0))
            if dep in chosen or dep in provided or dep in skip:
                continue
            hit = by_name(dep)
            if hit is None:
                cands = providers.get(dep, [])
                hit = next((c for c in cands if c[1]["NAME"][0] in chosen), cands[0] if cands else None)
                if hit is None:
                    missing.append(dep)
                    continue
                if hit[1]["NAME"][0] in chosen or hit[1]["NAME"][0] in skip:
                    provided.add(dep)
                    continue
            f = hit[1]
            chosen[f["NAME"][0]] = hit
            provided.update(base(p) for p in f.get("PROVIDES", []))
            queue.extend(f.get("DEPENDS", []))
        if missing:
            raise SystemExit(f"lock: no package for: {' '.join(sorted(set(missing)))}")
        return chosen

    chosen = resolve(wanted)
    first = resolve(boot)
    if set(first) - set(chosen):
        raise SystemExit(f"lock: --boot packages outside the set: {' '.join(sorted(set(first) - set(chosen)))}")

    csize = isize = 0
    for name in sorted(chosen):
        repo, f = chosen[name]
        print(repo, f["FILENAME"][0], f["SHA256SUM"][0], f["CSIZE"][0], "boot" if name in first else "-")
        csize += int(f["CSIZE"][0])
        isize += int(f["ISIZE"][0])
    print(f"lock: {len(chosen)} packages, {csize / 2**20:.0f} MiB to download, "
          f"{isize / 2**20:.0f} MiB installed", file=sys.stderr)


main()
