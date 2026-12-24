#!/usr/bin/env python3
"""Fail closed if a simulator's system language/region differs from the capture."""
import plistlib
import subprocess
import sys


def validate(preferences, locale):
    expected = {
        "ru-RU": ({"ru", "ru-ru"}, "ru_RU"),
        "en-US": ({"en", "en-us"}, "en_US"),
        "kk-KZ": ({"kk", "kk-kz", "kk-cyrl", "kk-cyrl-kz"}, "kk_KZ"),
    }
    languages_allowed, region = expected[locale]
    languages = preferences.get("AppleLanguages")
    actual_region = preferences.get("AppleLocale")
    if not isinstance(languages, list) or not languages or not isinstance(languages[0], str):
        raise ValueError("Simulator system language is unavailable")
    actual_language = languages[0].replace("_", "-").lower()
    if actual_language not in languages_allowed or actual_region != region:
        raise ValueError(f"Simulator system language/region does not match {locale}: {languages[0]} / {actual_region}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: system-locale.py UDID ru-RU|en-US|kk-KZ")
    try:
        raw = subprocess.check_output(["xcrun", "simctl", "spawn", sys.argv[1], "defaults", "export", "-g", "-"])
        validate(plistlib.loads(raw), sys.argv[2])
    except (subprocess.CalledProcessError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        sys.exit(f"Capture stopped: {error}")
