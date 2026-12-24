import { createHash } from "node:crypto";
import { promises as fs } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sharp from "sharp";
import { buildJobs } from "./jobs.mjs";
import { jobKey, selectLocales } from "./locales.mjs";
import { siteArtifactName, siteWidgetArtifacts } from "./site-artifacts.mjs";
import { entryPath, normalizeManifest, verifyCapture, verifyManifestSource, verifyRenderedJob } from "./provenance.mjs";

const root = fileURLToPath(new URL("../", import.meta.url));
const website = path.resolve(root, "../../Website");
const read = async (relative) => JSON.parse(await fs.readFile(path.join(root, relative), "utf8"));
const hash = (bytes) => createHash("sha256").update(bytes).digest("hex");
try {
  const args = process.argv.slice(2);
  if (args.length && (args.length !== 2 || args[0] !== "--locale"))
    throw new Error("Используйте --locale ru-RU|en-US|kk-KZ|all.");
  const locales = selectLocales(args[1]);
  const catalog = await read("studio/catalog.json");
  const frames = await read(catalog.mockups);
  const { entries } = normalizeManifest(await read("output/manifest.json"));
  const provenance = await read("capture/provenance.json");
  const byJob = new Map(entries.map((entry) => [jobKey(entry), entry]));
  if (byJob.size !== entries.length) throw new Error("Манифест содержит повторные задания.");
  const files = [];
  for (const locale of locales) {
    const jobs = buildJobs(catalog, frames, locale).filter((job) => job.device === "site");
    for (const job of jobs) {
      const entry = byJob.get(jobKey(job));
      if (entry?.status !== "ready" || entry.release !== catalog.release ||
          entry.path !== entryPath(job) || entry.commit !== catalog.commit)
        throw new Error(`${jobKey(job)}: сначала выполните npm run render -- --device site --locale ${locale}.`);
      verifyRenderedJob(job, entry);
      const bytes = await fs.readFile(path.join(root, "output", entry.path));
      const metadata = await sharp(bytes).metadata();
      if (hash(bytes) !== entry.sha256 || metadata.width !== entry.width ||
          metadata.height !== entry.height || metadata.space !== "srgb" ||
          Boolean(metadata.hasAlpha) !== Boolean(job.transparent))
        throw new Error(`${entry.path}: хеш или геометрия изменились после рендера.`);
      if (!Array.isArray(entry.sources) || entry.sources.length !== job.sources.length)
        throw new Error(`${jobKey(job)}: не совпадают источники задания.`);
      for (const [index, source] of job.sources.entries()) {
        const captured = await fs.readFile(path.join(root, source));
        const checksum = hash(captured);
        if (entry.sources?.[index]?.path !== source || entry.sources[index].sha256 !== checksum)
          throw new Error(`${source}: исходник изменился после рендера.`);
        verifyCapture(locale, source, provenance.sources?.[source], await sharp(captured).metadata(), checksum, provenance.sources);
        verifyManifestSource(source, entry.sources[index], provenance.sources?.[source]);
      }
      files.push({
        name: siteArtifactName(job),
        bytes,
      });
    }
    for (const { input, name } of siteWidgetArtifacts(catalog, locale)) {
      const original = await fs.readFile(path.join(root, input));
      const image = sharp(original);
      verifyCapture(locale, input, provenance.sources?.[input], await image.metadata(), hash(original), provenance.sources);
      files.push({
        name,
        bytes: path.extname(input) === ".webp" ? original : await image.webp({ quality: 93, alphaQuality: 100, effort: 6 }).toBuffer(),
      });
    }
  }
  // Validate and encode every requested locale before touching any website file.
  for (const { name, bytes } of files) {
    const filename = path.join(website, name);
    await fs.mkdir(path.dirname(filename), { recursive: true });
    await fs.writeFile(filename, bytes);
  }
  console.log(`Подготовлено ${files.length} изображений (${locales.join(", ")}). Публикация выполняется отдельно.`);
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
