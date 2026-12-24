#!/usr/bin/env python3
"""Record baseline metadata for actual captured files; never infer it from folder names."""
import argparse, datetime, fcntl, hashlib, json, os, pathlib, struct, subprocess

parser = argparse.ArgumentParser()
parser.add_argument("--release", default="v1.13.0")
parser.add_argument("--locale", default="ru-RU", choices=("ru-RU", "en-US", "kk-KZ"))
parser.add_argument("--repo")
parser.add_argument("--commit")
parser.add_argument("--device")
parser.add_argument("--runtime")
parser.add_argument("--udid")
parser.add_argument("files", nargs="+")
args = parser.parse_args()
if args.repo:
    args.commit = subprocess.check_output(["git", "-C", args.repo, "rev-parse", args.release + "^{commit}"], text=True).strip()
if args.udid and (not args.device or not args.runtime):
    inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "-j"]))
    found = [(runtime, device) for runtime, devices in inventory["devices"].items()
             for device in devices if device["udid"] == args.udid]
    if len(found) != 1: parser.error("Capture simulator not found: " + args.udid)
    runtime, device = found[0]
    args.device = device.get("deviceTypeIdentifier", device["name"]).split(".")[-1].replace("-", " ")
    args.runtime = runtime.split(".")[-1]
if not all([args.commit, args.device, args.runtime]):
    parser.error("Supply --repo/--udid or explicit --commit/--device/--runtime")
if args.locale != "ru-RU":
    if not args.repo:
        parser.error("Localized provenance requires --repo to verify the selected commit")
    if args.commit != os.environ.get("MALYSH_CAPTURE_REVIEWED_REF"):
        parser.error("Localized provenance requires the exact reviewed capture commit")
    try:
        raw_catalog = subprocess.check_output(
            ["git", "-C", args.repo, "show", args.commit + ":Resources/Localizable.xcstrings"],
            stderr=subprocess.DEVNULL,
        )
        strings = json.loads(raw_catalog)["strings"]
        language = {"en-US": "en-US", "kk-KZ": "kk-Cyrl"}[args.locale]
        if not any(entry.get("localizations", {}).get(language, {}).get("stringUnit", {}).get("value")
                   for entry in strings.values()):
            parser.error("Selected capture revision does not contain the requested app locale: " + language)
    except (subprocess.CalledProcessError, ValueError, KeyError):
        parser.error("Selected capture revision does not contain a valid localization catalog")
base = pathlib.Path(__file__).resolve().parent.parent
manifest = base / "capture/provenance.json"
lock_path = base / ".cache/capture-provenance.lock"
lock_path.parent.mkdir(parents=True, exist_ok=True)
lock = lock_path.open("a")
fcntl.flock(lock, fcntl.LOCK_EX)
data = json.loads(manifest.read_text()) if manifest.exists() else {"sources": {}}
if args.locale == "ru-RU":
    data.update({"release": args.release, "commit": args.commit})
for filename in args.files:
    path = pathlib.Path(filename).resolve()
    try:
        raw_parts = path.relative_to(base / "raw").parts
    except ValueError:
        parser.error("Capture must be under raw: " + filename)
    if not raw_parts or (args.locale == "ru-RU" and raw_parts[0] in {"ru-RU", "en-US", "kk-KZ"}) or (
        args.locale != "ru-RU" and raw_parts[0] != args.locale
    ):
        parser.error("Capture path does not match locale: " + filename)
    relative = path.relative_to(base).as_posix()
    raw = path.read_bytes()
    item = {
        "release": args.release, "commit": args.commit, "locale": args.locale,
        "device": args.device, "runtime": args.runtime,
        "scene": path.stem, "sha256": hashlib.sha256(raw).hexdigest(),
        "exportedAt": datetime.datetime.fromtimestamp(path.stat().st_mtime, datetime.timezone.utc).isoformat(),
        "method": "native simulator screenshot",
        "fixture": "capture/watch-fixture.py" if "/watch/" in relative else "capture/Fixture.swift",
        "syntheticData": True,
    }
    if path.suffix.lower() == ".png":
        if raw[:8] != b"\x89PNG\r\n\x1a\n": raise ValueError("Not a PNG: " + filename)
        width, height = struct.unpack(">II", raw[16:24])
        item["dimensions"] = [width, height]
    if path.suffix.lower() == ".webp":
        try:
            # Decode the exact bytes being hashed. ImageMagick is already part
            # of the capture toolchain; reject damaged and multi-frame images.
            result = subprocess.run(
                ["magick", "-regard-warnings", "webp:-", "-format", "%m %w %h\n", "info:"],
                input=raw, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                check=True,
            )
        except FileNotFoundError:
            parser.error("ImageMagick (magick) is required to read WebP dimensions")
        except subprocess.CalledProcessError as error:
            parser.error("Invalid WebP: " + filename + ": " + error.stderr.decode(errors="replace").strip())
        fields = result.stdout.split()
        if len(fields) != 3 or fields[0] != b"WEBP" or not all(field.isdigit() for field in fields[1:]):
            parser.error("Expected one static WebP image: " + filename)
        width, height = map(int, fields[1:])
        if width < 1 or height < 1:
            parser.error("Invalid WebP dimensions: " + filename)
        item["dimensions"] = [width, height]
        item["method"] = "WebP derived from a native simulator capture"
    if path.name == "15-pediatrician-report.png": item["method"] = "first page raster of native exported PDF, unmodified content"
    if path.suffix.lower() == ".pdf": item["method"] = "native app PDF export, copied unchanged from isolated Documents"
    if path.name.startswith("16-live-activities-"):
        item["fixture"] = "capture/LiveActivityScene.swift"
        item["presentationMode"] = "native ActivityKit system layout, DEBUG presentation demonstration"
        item["productionCaveat"] = "Regular app cancels its feeding reminder when breastfeeding starts; only this isolated capture fixture bypasses reconciliation."
    data["sources"][relative] = item
temporary = manifest.with_suffix(".json.tmp")
temporary.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
temporary.replace(manifest)
print(manifest)
