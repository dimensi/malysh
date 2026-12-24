#!/usr/bin/env python3
"""Prepare XCTest attachments and native evidence before publishing any capture."""
import json, pathlib, re, shutil, subprocess, sys, tempfile

capture, repo, release, udid, attachments, output, locale = sys.argv[1:]
capture, attachments, output = map(pathlib.Path, [capture, attachments, output])
with tempfile.TemporaryDirectory(prefix="malysh-finalize-") as temporary:
    staging = pathlib.Path(temporary)
    files, extras, private = [], [], []
    for test in json.loads((attachments / "manifest.json").read_text()):
        for item in test["attachments"]:
            match = re.match(r"^(\d+[a-z]?-[a-z-]+)(?=[_.]|$)", item["suggestedHumanReadableName"])
            if not match or not item["exportedFileName"].lower().endswith(".png"):
                continue
            name = match[1] + ".png"
            source = attachments / item["exportedFileName"]
            if name == "19-pro-paywall.png":
                private.append((source, capture.parent / ".cache/private" / (locale if locale != "ru-RU" else "") / name))
            else:
                files.append((source, output / name))
    names = {target.name for _, target in files}
    if "15-pediatrician-pdf.png" in names or "16-live-activities-lock-screen.png" in names:
        container = pathlib.Path(subprocess.check_output(["xcrun", "simctl", "get_app_container", udid,
                                                         "dev.dimensi.malysh", "data"], text=True).strip())
        if "15-pediatrician-pdf.png" in names:
            pdf = staging / "15-pediatrician-report.pdf"
            png = staging / "15-pediatrician-report.png"
            shutil.copyfile(container / "Documents/StorefrontReport.pdf", pdf)
            subprocess.run(["swift", str(capture / "raster-pdf.swift"), str(pdf), str(png)], check=True)
            files.extend([(pdf, output / pdf.name), (png, output / png.name)])
        if "16-live-activities-lock-screen.png" in names:
            evidence = staging / "16-live-activities-state.json"
            shutil.copyfile(container / "Documents/StorefrontLiveActivities.json", evidence)
            json.loads(evidence.read_text())
            extras.append((evidence, output / evidence.name))
    if files:
        command = [sys.executable, str(capture / "publish-capture.py"), "--capture", str(capture),
                   "--repo", repo, "--release", release, "--locale", locale, "--udid", udid]
        for source, target in files:
            command.extend(["--file", str(source), str(target)])
        for source, target in extras:
            command.extend(["--extra", str(source), str(target)])
        subprocess.run(command, check=True)
    elif locale != "ru-RU" and not private:
        raise RuntimeError("No public localized captures were exported.")
    for source, target in private:
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
