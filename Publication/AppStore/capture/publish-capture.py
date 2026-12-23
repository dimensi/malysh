#!/usr/bin/env python3
"""Prepare provenance in isolation, then publish a batch with rollback on errors."""
import argparse
import fcntl
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("--capture", required=True)
parser.add_argument("--repo", required=True)
parser.add_argument("--release", required=True)
parser.add_argument("--udid", required=True)
parser.add_argument("--locale", required=True)
parser.add_argument("--file", action="append", nargs=2, default=[], metavar=("SOURCE", "TARGET"))
parser.add_argument("--extra", action="append", nargs=2, default=[], metavar=("SOURCE", "TARGET"))
args = parser.parse_args()
capture = pathlib.Path(args.capture).resolve()
base = capture.parent
if not args.file:
    parser.error("No public captures")

# All writers use this stable lock, covering read, merge, replace and rollback.
lock_path = base / ".cache/capture-provenance.lock"
lock_path.parent.mkdir(parents=True, exist_ok=True)
lock = lock_path.open("a")
fcntl.flock(lock, fcntl.LOCK_EX)
with tempfile.TemporaryDirectory(prefix="malysh-publish-") as temporary:
    staging = pathlib.Path(temporary)
    (staging / "capture").mkdir()
    shutil.copy2(capture / "record-provenance.py", staging / "capture/record-provenance.py")
    shutil.copy2(capture / "provenance.json", staging / "capture/provenance.json")
    targets = set()
    staged_files = []
    publication = []
    for index, (source, target) in enumerate(args.file + args.extra):
        target = pathlib.Path(target).resolve()
        relative = target.relative_to(base)
        if relative.parts[0] != "raw" or target in targets:
            raise ValueError("Invalid or repeated capture target: " + str(target))
        targets.add(target)
        staged = staging / relative
        staged.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, staged)
        if index < len(args.file):
            staged_files.append(str(staged))
        publication.append((staged, target))
    subprocess.run([sys.executable, str(staging / "capture/record-provenance.py"),
                    "--repo", args.repo, "--release", args.release, "--locale", args.locale,
                    "--udid", args.udid, *staged_files], check=True)
    publication.append((staging / "capture/provenance.json", capture / "provenance.json"))

    # Prepare same-volume replacement files and backups before changing any target.
    prepared = []
    replaced = []
    backups = []
    try:
        for source, target in publication:
            target.parent.mkdir(parents=True, exist_ok=True)
            existed = target.exists()
            backup = None
            if existed:
                fd, name = tempfile.mkstemp(prefix=".capture-backup-", dir=target.parent)
                os.close(fd)
                backup = pathlib.Path(name)
                backups.append(backup)
                shutil.copy2(target, backup)
            fd, name = tempfile.mkstemp(prefix=".capture-", dir=target.parent)
            os.close(fd)
            prepared.append((pathlib.Path(name), target, backup, existed))
            shutil.copy2(source, name)
        for replacement, target, backup, existed in prepared:
            os.replace(replacement, target)
            replaced.append((target, backup, existed))
    except BaseException:
        for target, backup, existed in reversed(replaced):
            if existed:
                os.replace(backup, target)
            else:
                target.unlink(missing_ok=True)
        raise
    finally:
        for replacement, _, _, _ in prepared:
            replacement.unlink(missing_ok=True)
        for backup in backups:
            backup.unlink(missing_ok=True)
