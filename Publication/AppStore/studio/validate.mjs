import { createHash } from "node:crypto";
import { promises as fs } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sharp from "sharp";
import { buildJobs } from "./jobs.mjs";
import { defaultLocale, jobKey, locales, selectLocales } from "./locales.mjs";
import { entryPath, normalizeManifest, verifyCapture, verifyManifestSource, verifyRenderedJob } from "./provenance.mjs";

const root = fileURLToPath(new URL("../", import.meta.url));
const output = path.join(root, "output");
const read = async (relative) => JSON.parse(await fs.readFile(path.join(root, relative), "utf8"));
const hash = (bytes) => createHash("sha256").update(bytes).digest("hex");
try {
  let selected = locales;
  let complete = false;
  for (let i = 2; i < process.argv.length; i++) {
    const arg = process.argv[i];
    if (arg === "--require-complete") complete = true;
    else if (arg === "--locale" && process.argv[i + 1]) selected = selectLocales(process.argv[++i]);
    else throw new Error("Используйте --locale ru-RU|en-US|kk-KZ|all и/или --require-complete.");
  }
  const catalog = await read("studio/catalog.json");
  const frames = await read(catalog.mockups);
  const rawManifest = await read("output/manifest.json");
  const manifest = normalizeManifest(rawManifest);
  const current = await read("capture/provenance.json");
  const jobs = new Map(locales.flatMap((locale) => buildJobs(catalog, frames, locale)).map((job) => [jobKey(job), job]));
  const seen = new Set();
  const counts = new Map(selected.map((locale) => [locale, { ready: 0, pending: 0 }]));
  for (const job of jobs.values()) {
    if (counts.has(job.locale)) counts.get(job.locale).pending++;
  }
  for (const entry of manifest.entries) {
    const key = jobKey(entry);
    const job = jobs.get(key);
    if (!job || seen.has(key) || !["ready", "pending", "incomplete"].includes(entry.status) ||
        !Object.hasOwn(entry, "locale"))
      throw new Error(`${key}: неожиданный, повторный или неполный объект manifest.json.`);
    seen.add(key);
    if (!selected.includes(entry.locale)) continue;
    if (entry.status !== "ready") {
      console.log(`Ожидает съёмки · ${key}`);
      continue;
    }
    if (entry.path !== entryPath(job)) throw new Error(`${key}: неверный путь файла.`);
    verifyRenderedJob(job, entry);
    const bytes = await fs.readFile(path.join(output, entry.path));
    const info = await sharp(bytes).metadata();
    if (info.width !== entry.width || info.height !== entry.height ||
        (!job.transparent && job.layout !== "document" &&
         (info.width !== job.width || info.height !== job.height)))
      throw new Error(`${entry.path}: размеры не соответствуют заданию и манифесту.`);
    if (info.space !== "srgb")
      throw new Error(`${entry.path}: требуется цветовое пространство sRGB.`);
    if (Boolean(info.hasAlpha) !== Boolean(job.transparent))
      throw new Error(`${entry.path}: неверный альфа-канал.`);
    if (hash(bytes) !== entry.sha256)
      throw new Error(`${entry.path}: файл изменён после рендера.`);
    if (!job.artwork) {
      if (!Array.isArray(entry.sources) || entry.sources.length !== job.sources.length)
        throw new Error(`${key}: не совпадают источники задания.`);
      for (const [index, source] of entry.sources.entries()) {
        if (source.path !== job.sources[index]) throw new Error(`${key}: неверный путь исходника.`);
        const sourceBytes = await fs.readFile(path.join(root, source.path));
        const metadata = await sharp(sourceBytes).metadata();
        const checksum = hash(sourceBytes);
        if (source.sha256 !== checksum ||
            (entry.locale !== defaultLocale && source.locale !== entry.locale))
          throw new Error(`${source.path}: SHA-256 или локаль манифеста не совпадает.`);
        verifyCapture(entry.locale, source.path, current.sources?.[source.path], metadata, checksum, current.sources);
        verifyManifestSource(source.path, source, current.sources?.[source.path]);
      }
    }
    counts.get(entry.locale).ready++;
    counts.get(entry.locale).pending--;
  }
  const expected = rawManifest.schemaVersion === 1
    ? [...jobs.values()].filter((job) => job.locale === defaultLocale)
    : [...jobs.values()];
  if (expected.some((job) => !seen.has(jobKey(job))))
    throw new Error("Не все задания представлены в манифесте.");
  for (const [locale, { ready, pending }] of counts) {
    console.log(`${locale}: ${ready} проверено, ${pending} ожидают рендера или съёмки.`);
  }
  if (![...counts.values()].some(({ ready }) => ready))
    throw new Error("В выбранных локалях пока нет готовых изображений.");
  if (complete && [...counts.values()].some(({ pending }) => pending))
    throw new Error("Набор не завершён. Перед публикацией пересоберите недостающие локали.");
  console.log(`Галерея: ${path.join(output, "index.html")}`);

} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
