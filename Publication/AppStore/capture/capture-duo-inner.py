#!/usr/bin/env python3
"""XCTest navigates; simctl captures display 3 while each real screen is held."""
import argparse, os, pathlib, shutil, struct, subprocess, sys, tempfile, time

capture = pathlib.Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("udid")
parser.add_argument("output", nargs="?")
parser.add_argument("--locale", choices=("ru-RU", "en-US", "kk-KZ"),
                    default=os.environ.get("MALYSH_CAPTURE_LOCALE", "ru-RU"))
args = parser.parse_args()
if args.locale not in ("ru-RU", "en-US", "kk-KZ"):
    parser.error("Unsupported MALYSH_CAPTURE_LOCALE")
udid = args.udid
raw = capture.parent / "raw"
if args.locale != "ru-RU":
    raw /= args.locale
output = pathlib.Path(args.output or raw / "duo-inner").resolve()
repository = os.environ.get("MALYSH_CAPTURE_REPO", str(capture.parents[2]))
release = os.environ.get("MALYSH_CAPTURE_REF", "v1.13.0")
release = subprocess.check_output(["git", "-C", repository, "rev-parse", "--verify", release + "^{commit}"], text=True).strip()
if args.locale != "ru-RU" and release != os.environ.get("MALYSH_CAPTURE_REVIEWED_REF"):
    parser.error("Localized capture requires the exact reviewed commit")
names = ["01-today", "04-history", "05-statistics", "06-profile", "08-gallery"]
temporary = tempfile.TemporaryDirectory(prefix="duo-inner-capture.")
staging = pathlib.Path(temporary.name)
log = staging / "capture.log"
environment = dict(os.environ, MALYSH_CAPTURE_NATIVE_DISPLAY="3", MALYSH_CAPTURE_REF=release)
with log.open("w") as stream:
    process = subprocess.Popen(["bash", str(capture / "capture-iphone.sh"), "--locale", args.locale, udid, str(output),
                                "MalyshUITests/StorefrontScenes/testDuoScreens"],
                               env=environment, stdout=stream, stderr=subprocess.STDOUT)
    completed = set()
    while process.poll() is None:
        text = log.read_text(errors="replace")
        for name in names:
            if name not in completed and "Added attachment named '" + name + "'" in text:
                subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", "--display=3",
                                str(staging / (name + ".png"))], check=True)
                completed.add(name)
        time.sleep(0.2)
    status = process.wait()
if status or completed != set(names):
    raise RuntimeError("Duo capture incomplete.\n" + log.read_text(errors="replace"))
for name in names:
    source = staging / (name + ".png")
    size = struct.unpack(">II", source.read_bytes()[16:24])
    if size not in [(2853, 2007), (2007, 2853)]: raise ValueError("Wrong inner dimensions: " + str(size))
    mean = float(subprocess.check_output(["magick", str(source), "-alpha", "off", "-format", "%[fx:mean]", "info:"], text=True))
    if mean < 0.001: raise ValueError("Black inner screenshot rejected: " + str(source))
subprocess.run([sys.executable, str(capture / "system-locale.py"), udid, args.locale], check=True)
command = [sys.executable, str(capture / "publish-capture.py"), "--capture", str(capture),
           "--repo", repository, "--release", release, "--locale", args.locale, "--udid", udid]
for name in names:
    command.extend(["--file", str(staging / (name + ".png")), str(output / (name + ".png"))])
subprocess.run(command, check=True)
print("Native inner display captured.")
