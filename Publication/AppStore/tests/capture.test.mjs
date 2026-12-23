import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { mkdtemp, mkdir, readFile, rm, writeFile, copyFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const exec = promisify(execFile);
const capture = fileURLToPath(new URL("../capture/", import.meta.url));

test("LOC-P: concurrent provenance updates preserve every capture", async () => {
  const base = await mkdtemp(path.join(os.tmpdir(), "malysh-provenance-test-"));
  try {
    await mkdir(path.join(base, "capture"));
    await mkdir(path.join(base, "raw"));
    await copyFile(path.join(capture, "record-provenance.py"), path.join(base, "capture/record-provenance.py"));
    await writeFile(path.join(base, "capture/provenance.json"), JSON.stringify({ sources: {} }));
    const inputs = await Promise.all(Array.from({ length: 12 }, async (_, index) => {
      const filename = path.join(base, "raw", `${index}.png`);
      const header = Buffer.alloc(24);
      Buffer.from("89504e470d0a1a0a", "hex").copy(header);
      header.writeUInt32BE(8, 16);
      header.writeUInt32BE(10, 20);
      await writeFile(filename, header);
      return filename;
    }));
    await Promise.all(inputs.map((filename) => exec("python3", [
      path.join(base, "capture/record-provenance.py"), "--commit", "a".repeat(40),
      "--device", "test", "--runtime", "test", filename,
    ])));
    const result = JSON.parse(await readFile(path.join(base, "capture/provenance.json")));
    assert.equal(Object.keys(result.sources).length, inputs.length);
  } finally {
    await rm(base, { recursive: true, force: true });
  }
});

test("LOC-P: private-only localized capture is retained without publishing", async () => {
  const base = await mkdtemp(path.join(os.tmpdir(), "malysh-private-test-"));
  try {
    const attachments = path.join(base, "attachments");
    await mkdir(attachments);
    await writeFile(path.join(attachments, "image.png"), "synthetic fixture");
    await writeFile(path.join(attachments, "manifest.json"), JSON.stringify([{
      attachments: [{ suggestedHumanReadableName: "19-pro-paywall", exportedFileName: "image.png" }],
    }]));
    await exec("python3", [path.join(capture, "finalize-capture.py"),
      path.join(base, "capture"), base, "unused", "unused", attachments,
      path.join(base, "raw/en-US"), "en-US"]);
    assert.equal(await readFile(path.join(base, ".cache/private/en-US/19-pro-paywall.png"), "utf8"), "synthetic fixture");
  } finally {
    await rm(base, { recursive: true, force: true });
  }
});

test("LOC-P: simulator system language cannot be mislabeled as the capture locale", async () => {
  const code = `
import runpy, sys
validate = runpy.run_path(sys.argv[1])["validate"]
for locale, language, region in [
    ("ru-RU", "ru-RU", "ru_RU"), ("en-US", "en-US", "en_US"),
    ("kk-KZ", "kk-Cyrl-KZ", "kk_KZ"),
]:
    validate({"AppleLanguages": [language], "AppleLocale": region}, locale)
for locale, prefs in [
    ("ru-RU", {"AppleLanguages": ["en-US"], "AppleLocale": "en_US"}),
    ("kk-KZ", {"AppleLanguages": ["kk-Latn-KZ"], "AppleLocale": "kk_KZ"}),
    ("kk-KZ", {"AppleLanguages": ["kk-Arab-KZ"], "AppleLocale": "kk_KZ"}),
    ("ru-RU", {"AppleLanguages": ["ru-Latn-RU"], "AppleLocale": "ru_RU"}),
    ("en-US", {"AppleLanguages": ["en-GB"], "AppleLocale": "en_US"}),
    ("en-US", {"AppleLanguages": [], "AppleLocale": "en_US"}),
]:
    try: validate(prefs, locale)
    except ValueError: continue
    raise AssertionError("wrong or unknown system language was accepted")
`;
  await exec("python3", ["-c", code, path.join(capture, "system-locale.py")]);
});
