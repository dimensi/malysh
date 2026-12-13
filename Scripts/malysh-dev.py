#!/usr/bin/env python3
import argparse
import base64
import ctypes as C
import html
import json
import os
import plistlib
import re
import secrets
import signal
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import URLError
from urllib.parse import quote
from urllib.request import HTTPRedirectHandler, build_opener


BUNDLE = "dev.dimensi.malysh.dev"
APP = Path("DerivedData/Build/Products/Dev-iphoneos/Malysh.app")
GROUP_KEY = "com.apple.security.application-groups"
GROUP = [f"group.{BUNDLE}"]
CONFIG = Path.home() / ".config/malysh/dev.json"
DNS_LABEL = r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?"


def load_config(command_name):
    try:
        config = json.loads(CONFIG.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        raise RuntimeError(f"Не удалось прочитать JSON: {CONFIG}") from None
    if not isinstance(config, dict):
        raise RuntimeError("Конфиг должен быть объектом JSON")

    udid = config.get("iphoneUDID")
    if not isinstance(udid, str) or not re.fullmatch(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{16}|[0-9a-fA-F]{40}", udid):
        raise RuntimeError("В конфиге нужен корректный iphoneUDID")

    if command_name == "link":
        for key, pattern in (
            ("portlightSSHHost", rf"{DNS_LABEL}(?:\.{DNS_LABEL})*"),
            ("portlightDomain", rf"{DNS_LABEL}(?:\.{DNS_LABEL})+"),
        ):
            value = config.get(key)
            if not isinstance(value, str) or len(value) > 253 or not re.fullmatch(pattern, value):
                raise RuntimeError(f"В конфиге нужен корректный {key}")

    return config


def command(*args, capture=False):
    return subprocess.run(
        args, check=True, stdout=subprocess.PIPE if capture else sys.stderr
    ).stdout


def check_keychain():
    security = C.CDLL("/System/Library/Frameworks/Security.framework/Security")
    foundation = C.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
    security.SecKeychainCopyDefault.argtypes = [C.POINTER(C.c_void_p)]
    security.SecKeychainGetStatus.argtypes = [C.c_void_p, C.POINTER(C.c_uint32)]
    foundation.CFRelease.argtypes = [C.c_void_p]
    foundation.CFRelease.restype = None
    keychain = C.c_void_p()
    result = security.SecKeychainCopyDefault(C.byref(keychain))
    if result:
        raise RuntimeError(f"Не удалось получить связку ключей по умолчанию ({result})")

    try:
        status = C.c_uint32()
        result = security.SecKeychainGetStatus(keychain, C.byref(status))
        if result or not status.value & 1:  # kSecUnlockStateStatus
            raise RuntimeError(f"Связка ключей закрыта или недоступна ({result})")
    finally:
        foundation.CFRelease(keychain)


def verify_app(udid):
    command("codesign", "--verify", "--deep", "--strict", APP)
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != BUNDLE:
        raise RuntimeError(f"Ожидался bundle ID {BUNDLE}")

    ios_extensions = [
        APP / "PlugIns/MalyshWidgets.appex",
        APP / "PlugIns/MalyshPartnerNotifications.appex",
    ]
    watch = APP / "Watch/MalyshWatch.app"
    watch_widget = watch / "PlugIns/MalyshWatchWidgets.appex"
    for bundle in [APP, *ios_extensions, watch, watch_widget]:
        entitlements = plistlib.loads(command(
            "codesign", "-d", "--xml", "--entitlements", "-", bundle, capture=True
        ))
        expected = {GROUP_KEY: GROUP}
        if bundle == APP:
            expected.update({
                "com.apple.developer.icloud-container-environment": "Development",
                "com.apple.developer.icloud-container-identifiers": [f"iCloud.{BUNDLE}"],
                "com.apple.developer.icloud-services": ["CloudKit"],
                "aps-environment": "development",
            })
        for key, value in expected.items():
            if entitlements.get(key) != value:
                raise RuntimeError(f"{bundle.name}: неверный entitlement {key}")

    for bundle in [APP, *ios_extensions]:
        profile = plistlib.loads(command(
            "security", "cms", "-D", "-i", bundle / "embedded.mobileprovision", capture=True
        ))
        if udid.upper() not in {device.upper() for device in profile.get("ProvisionedDevices", [])}:
            raise RuntimeError(f"{bundle.name}: указанный iPhone отсутствует в профиле")
    return info


def build(udid):
    root = Path(command("git", "rev-parse", "--show-toplevel", capture=True).decode().strip())
    if root != Path.cwd() or not Path("Malysh.xcworkspace").is_dir():
        raise RuntimeError("Запустите из корня worktree Malysh")
    sha = command("git", "rev-parse", "--short", "HEAD", capture=True).decode().strip()
    print(f"Git: {sha}", file=sys.stderr, flush=True)
    check_keychain()
    command(
        "xcodebuild", "-workspace", "Malysh.xcworkspace", "-scheme", "Malysh",
        "-configuration", "Dev", "-destination", "generic/platform=iOS",
        "-derivedDataPath", "DerivedData", "-quiet", "build",
    )
    return verify_app(udid)


def install(udid):
    device = ("--device", udid)
    command("xcrun", "devicectl", "device", "install", "app", *device, APP)
    output = command(
        "xcrun", "devicectl", "device", "info", "apps", *device,
        "--bundle-id", BUNDLE, "--json-output", "-", capture=True
    )
    if not any(app.get("bundleIdentifier") == BUNDLE for app in json.loads(output)["result"]["apps"]):
        raise RuntimeError(f"На iPhone не найдено {BUNDLE}")
    print(f"Установка {BUNDLE} подтверждена.")


def make_ipa(directory):
    payload = directory / "Payload"
    payload.mkdir()
    command("ditto", APP, payload / "Malysh.app")
    ipa = directory / "Malysh.ipa"
    command("ditto", "-c", "-k", "--keepParent", payload, ipa)
    return ipa


def page_icon(directory):
    source = Path("Resources/Assets.xcassets/AppIconDev.appiconset/AppIcon.png")
    if not source.is_file():
        return ""
    scaled = directory / "AppIcon.png"
    command("/usr/bin/sips", "-Z", "256", source, "--out", scaled, capture=True)
    return "data:image/png;base64," + base64.b64encode(scaled.read_bytes()).decode("ascii")


def install_page(install_url, ipa, info, icon):
    version = str(info.get("CFBundleShortVersionString", info["CFBundleVersion"]))
    details = f"Версия {version}"
    if ipa.is_file():
        size = f"{ipa.stat().st_size / 1_000_000:.1f}".replace(".", ",")
        details += f" · {size} МБ"
    image = f'<img class="icon" src="{html.escape(icon)}" alt="" width="96" height="96">' if icon else ""

    return ("""<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Малыш Dev</title>
<style>
  :root {
    color-scheme: light dark;
    --bg: #e1f3ef; --glow: #b3e8d6; --card: #fafffd; --border: #d2e9e2;
    --text: #102b25; --muted: #455f59; --button: #08634f; --pressed: #064b3d;
    --label: #fff; --focus: #08634f; --shadow: #15493c1a;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg: #0e211e; --glow: #1e4239; --card: #162d28; --border: #2e5048;
      --text: #f0faf5; --muted: #b3cbc2; --button: #a1ead0; --pressed: #7dd1b5;
      --label: #102b25; --focus: #a1ead0; --shadow: #0005;
    }
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    min-height: 100vh; min-height: 100svh;
    display: flex;
    padding: 16px;
    padding: max(16px, env(safe-area-inset-top)) max(16px, env(safe-area-inset-right))
             max(16px, env(safe-area-inset-bottom)) max(16px, env(safe-area-inset-left));
    background: radial-gradient(ellipse at 50% 16%, var(--glow), transparent 70%), var(--bg);
    color: var(--text);
    font: 1rem/1.45 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;
  }
  main {
    margin: auto;
    width: 100%; max-width: 428px;
    container-type: inline-size;
    padding: clamp(20px, 6vw, 32px);
    border: 1px solid var(--border); border-radius: 30px;
    background: var(--card); box-shadow: 0 16px 48px var(--shadow);
    text-align: center;
    overflow-wrap: anywhere;
  }
  .icon {
    display: block; margin: 0 auto 16px;
    border-radius: 23px; box-shadow: 0 6px 16px var(--shadow);
  }
  h1 { margin: 0; font-size: 2rem; line-height: 1.12; letter-spacing: -.035em; }
  .details { margin: 8px 0 22px; color: var(--muted); font-size: .9375rem; }
  a {
    display: flex; align-items: center; justify-content: center; gap: 10px;
    width: 100%; min-height: 56px; padding: 12px 16px;
    border-radius: 17px; background: var(--button); color: var(--label);
    font-size: 1.0625rem; font-weight: 650; line-height: 1.25; text-decoration: none;
  }
  a:focus-visible { outline: 3px solid var(--focus); outline-offset: 4px; }
  a:active { background: var(--pressed); }
  svg { flex: none; }
  .hint { margin: 14px 0 0; color: var(--muted); font-size: .875rem; }
  @container (width < 13em) {
    a { padding-inline: 8px; }
    a svg { display: none; }
  }
  @media (max-height: 400px) and (orientation: landscape) {
    main { padding-block: 16px; }
    .icon { width: 56px; height: 56px; border-radius: 13px; margin-bottom: 8px; }
    .details { margin: 6px 0 12px; }
    .hint { margin-top: 8px; }
  }
</style>
</head>
<body>
<main>
""" + f"""  {image}
  <h1>Малыш Dev</h1>
  <p class="details">{html.escape(details)}</p>
  <a href="{install_url}">
    <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor"
         stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M12 3v12m-4-4 4 4 4-4M5 16v3a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-3"/>
    </svg>
    <span>Установить на iPhone</span>
  </a>
  <p class="hint">Подтверди установку в системном окне iOS.</p>
</main>
</body>
</html>
""").encode()


def share_routes(prefix, url, ipa, info, icon=""):
    manifest_url = quote(url + "manifest.plist", safe="")
    install_url = html.escape(f"itms-services://?action=download-manifest&url={manifest_url}")
    page = install_page(install_url, ipa, info, icon)
    manifest = plistlib.dumps({"items": [{
        "assets": [{"kind": "software-package", "url": url + "Malysh.ipa"}],
        "metadata": {
            "bundle-identifier": BUNDLE,
            "bundle-version": info["CFBundleVersion"],
            "kind": "software",
            "title": "Малыш Dev",
        },
    }]})

    return {
        prefix: ("text/html; charset=utf-8", page),
        prefix + "manifest.plist": ("application/xml", manifest),
        prefix + "Malysh.ipa": ("application/octet-stream", ipa),
    }


class ShareHandler(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *_):
        pass

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        super().end_headers()

    def do_GET(self):
        path = self.requestline.split()[1]
        route = self.server.routes.get(path) if time.time() < self.server.expires else None
        if route is None:
            self.send_error(404)
            return

        mime, body = route
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(body.stat().st_size if isinstance(body, Path) else len(body)))
        self.end_headers()
        if self.command == "HEAD":
            return

        try:
            if isinstance(body, Path):
                with body.open("rb") as stream:
                    while time.time() < self.server.expires and (chunk := stream.read(128 * 1024)):
                        self.wfile.write(chunk)
            else:
                self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    do_HEAD = do_GET


PORTLIGHT_SCRIPT = """
import json
import subprocess
import time
import urllib.request

key = subprocess.check_output(
    ['docker', 'exec', 'portlight', 'printenv', 'PORTLIGHT_AGENT_TOKEN'], timeout=5
).decode().strip()
headers = {'Authorization': 'Bearer ' + key}

def api(endpoint, payload=None):
    data = None if payload is None else json.dumps(payload).encode()
    request = urllib.request.Request(
        'http://127.0.0.1:22870/v1/' + endpoint, data=data,
        headers={**headers, 'Content-Type': 'application/json'},
    )
    with urllib.request.urlopen(request, timeout=5) as response:
        return json.load(response)

def own(state):
    return [p for p in state['projects'] if p['port'] == port and p['path'] == path]

def ready(state):
    return any(p['id'] == project_id and p.get('slug') == slug
               and (p.get('remotePort') or 0) > 0 for p in own(state))

if action == 'find':
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        state = api('state')
        projects = own(state)
        if state['online'] and len(projects) == 1:
            p = projects[0]
            if p['available'] and not p['remembered'] and not p['enabled']:
                print(json.dumps(p['id']))
                break
        time.sleep(1)
    else:
        raise SystemExit(1)
elif action == 'enable':
    state = api('state')
    projects = own(state)
    if len(projects) != 1:
        raise SystemExit(1)
    p = projects[0]
    if p['id'] != project_id or not p['available'] or p['remembered'] or p['enabled']:
        raise SystemExit(1)
    # Portlight may otherwise displace an existing project using this slug.
    if any(q['id'] != project_id and q.get('slug') == slug for q in state['projects']):
        raise SystemExit(1)
    state = api('project', {'id': project_id, 'enabled': True, 'slug': slug})
    deadline = time.monotonic() + 30
    while not ready(state):
        if time.monotonic() >= deadline:
            raise SystemExit(1)
        time.sleep(1)
        state = api('state')
elif action == 'delete':
    for p in own(api('state')):
        if p['id'] == project_id and p.get('slug') == slug:
            api('project', {'id': project_id, 'delete': True})
            break
"""


def portlight(ssh_host, action, port, directory, slug, project_id=None):
    script = (
        f"action, port, path, slug, project_id = "
        f"{(action, port, str(directory), slug, project_id)!r}\n{PORTLIGHT_SCRIPT}"
    )
    try:
        result = subprocess.run(
            ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=6",
             ssh_host, "python3 -"],
            input=script, text=True, capture_output=True, check=True,
            timeout=22 if action == "delete" else 55,
        )
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        messages = {
            "find": "Portlight не обнаружил приватный локальный сервер",
            "enable": "Portlight не открыл временную ссылку",
            "delete": "Не удалось удалить временный проект Portlight",
        }
        raise RuntimeError(messages[action]) from None
    if action == "find":
        return json.loads(result.stdout)


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def wait_for_page(url, expected, expires):
    opener = build_opener(NoRedirect())
    deadline = min(time.time() + 15, expires)
    while time.time() < deadline:
        try:
            with opener.open(url, timeout=3) as response:
                if (response.status == 200 and response.read(len(expected) + 1) == expected
                        and time.time() < expires):
                    return
        except (URLError, TimeoutError):
            pass
        time.sleep(1)
    raise RuntimeError("Публичная страница установки недоступна")


def link(info, ssh_host, domain, ready_fd=None):
    root = Path.cwd()
    slug = "malysh-dev-" + secrets.token_hex(12)
    prefix = "/" + secrets.token_urlsafe(32) + "/"
    url = f"https://{slug}.{domain}{prefix}"
    with tempfile.TemporaryDirectory(prefix="malysh-dev-") as tmp:
        directory = Path(tmp).resolve()
        ipa = make_ipa(directory)
        icon = page_icon(directory)
        os.chdir(directory)
        project_id = None
        try:
            with ThreadingHTTPServer(("127.0.0.1", 0), ShareHandler) as server:
                port = server.server_port
                server.routes = share_routes(prefix, url, ipa, info, icon)
                server.expires = time.time() + 15 * 60
                worker = threading.Thread(target=server.serve_forever, daemon=True)
                worker.start()
                try:
                    project_id = portlight(ssh_host, "find", port, directory, slug)
                    portlight(ssh_host, "enable", port, directory, slug, project_id)
                    wait_for_page(url, server.routes[prefix][1], server.expires)
                    if ready_fd is None:
                        print(url, flush=True)
                    else:
                        with os.fdopen(ready_fd, "w", encoding="utf-8") as ready:
                            print(json.dumps([url, server.expires]), file=ready)
                    while time.time() < server.expires:
                        time.sleep(min(1, max(0, server.expires - time.time())))
                finally:
                    server.expires = 0
                    server.shutdown()
                    worker.join()
        finally:
            try:
                if project_id is not None:
                    unwinding = sys.exc_info()[0] is not None
                    try:
                        portlight(ssh_host, "delete", port, directory, slug, project_id)
                    except RuntimeError as error:
                        if not unwinding:
                            raise
                        print(f"Ошибка: {error}", file=sys.stderr)
            finally:
                os.chdir(root)


def background_link():
    with tempfile.TemporaryFile() as diagnostics:
        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd, encoding="utf-8") as ready:
            try:
                child = subprocess.Popen(
                    [sys.executable, str(Path(__file__).resolve()), "link", "--_ready-fd", str(write_fd)],
                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=diagnostics,
                    start_new_session=True, pass_fds=(write_fd,),
                )
            finally:
                os.close(write_fd)
            reported = False
            try:
                line = ready.readline()
                if not line:
                    status = child.wait()
                    diagnostics.seek(0)
                    detail = diagnostics.read().decode(errors="replace").strip()
                    raise RuntimeError(detail or f"Фоновая раздача не запустилась (код {status})")
                url, expires = json.loads(line)
                reported = True
            finally:
                if not reported and child.poll() is None:
                    child.terminate()
                    child.wait()

    expiry = datetime.fromtimestamp(expires).astimezone().isoformat(timespec="seconds")
    print(url, flush=True)
    print(f"Действует до {expiry}", file=sys.stderr, flush=True)


def interrupted(signum, _frame):
    raise SystemExit(128 + signum)


def main():
    parser = argparse.ArgumentParser(
        prog="malysh-dev", add_help=False,
        description="Локальная сборка и установка «Малыш Dev». Запускайте из корня worktree.",
        usage="malysh-dev {build,install,link} [--background]",
        epilog="build — собрать и проверить; install — установить на iPhone; "
               "link — выдать временную ссылку установки.",
    )
    parser.add_argument("-h", "--help", action="help", help="показать эту справку")
    parser.add_argument("command", choices=("build", "install", "link"), help="действие после сборки")
    parser.add_argument("--background", action="store_true", help="для link: вернуть ссылку и оставить раздачу в фоне")
    parser.add_argument("--_ready-fd", type=int, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if (args.background or args._ready_fd is not None) and args.command != "link":
        parser.error("--background применяется только к link")
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, interrupted)

    try:
        config = load_config(args.command)
        if args.background:
            background_link()
            return 0

        udid = config["iphoneUDID"]
        info = build(udid)
        if args.command == "install":
            install(udid)
        elif args.command == "link":
            link(info, config["portlightSSHHost"], config["portlightDomain"], args._ready_fd)
        else:
            print(f"Проверено: {APP}")
    except (OSError, RuntimeError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        print(f"Ошибка: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
