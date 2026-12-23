import { defaultLocale, outputPrefix } from "./locales.mjs";
import { createHash } from "node:crypto";
import { isDeepStrictEqual } from "node:util";
import path from "node:path";

export function jobFingerprint(job) {
  return createHash("sha256").update(JSON.stringify(job)).digest("hex");
}

export function prepareRenderJob(job, documentSize) {
  return {
    fingerprint: jobFingerprint(job),
    renderJob: documentSize ? { ...job, ...documentSize, transparent: false } : job,
  };
}

export function verifyRenderedJob(job, entry) {
  if ((job.locale !== defaultLocale || entry.jobFingerprint) && entry.jobFingerprint !== jobFingerprint(job))
    throw new Error(`${entry.path}: задание или перевод изменились после рендера; пересоберите материал.`);
}

export function verifyCapture(locale, filename, capture, metadata, sha256, sources = {}) {
  const legacyWidget = locale === defaultLocale &&
    ["raw/widget-light.webp", "raw/widget-dark.webp"].includes(filename);
  const validPath = locale === defaultLocale
    ? filename.startsWith("raw/") && !/^raw\/(?:ru-RU|en-US|kk-KZ)\//.test(filename)
    : filename.startsWith(`raw/${locale}/`);
  const text = (value) => typeof value === "string" && value.trim().length > 0;
  if (!validPath || path.posix.normalize(filename) !== filename || !capture || capture.locale !== locale ||
      !/^[a-f0-9]{40}$/i.test(capture.commit ?? "") ||
      !/^[a-f0-9]{64}$/i.test(capture.sha256 ?? "") ||
      !Array.isArray(capture.dimensions) || capture.dimensions.length !== 2 ||
      !capture.dimensions.every((size) => Number.isInteger(size) && size > 0) ||
      !text(capture.method) ||
      (!legacyWidget && (!text(capture.device) || !text(capture.runtime))) ||
      (locale !== defaultLocale && (!text(capture.release) ||
       capture.scene !== path.posix.parse(filename).name ||
       !["capture/Fixture.swift", "capture/watch-fixture.py", "capture/LiveActivityScene.swift"].includes(capture.fixture) ||
       !text(capture.exportedAt) || !Number.isFinite(Date.parse(capture.exportedAt)) || capture.syntheticData !== true)))
    throw new Error(`${filename}: требуется подлинная локализованная съёмка ${locale} с locale, commit, SHA-256 и размерами (capture/provenance.json).`);
  if (capture?.locale && capture.locale !== locale)
    throw new Error(`${filename}: локаль provenance не совпадает с ${locale}.`);
  if (capture?.dimensions &&
      (capture.dimensions[0] !== metadata.width || capture.dimensions[1] !== metadata.height))
    throw new Error(`${filename}: ${metadata.width}×${metadata.height} не соответствует размерам из capture/provenance.json.`);
  if (capture?.sha256 && capture.sha256 !== sha256)
    throw new Error(`${filename}: снимок изменён после записи provenance. Обновите capture/provenance.json.`);
  if (locale !== defaultLocale && Object.entries(sources).some(([path, item]) =>
    path.startsWith("raw/") && !/^raw\/(?:ru-RU|en-US|kk-KZ)\//.test(path) && item.sha256 === sha256))
    throw new Error(`${filename}: исходник совпадает с русским снимком; требуется локализованная съёмка.`);
  if (locale !== defaultLocale && Object.entries(sources).some(([sourcePath, item]) =>
    /^raw\/(?:en-US|kk-KZ)\//.test(sourcePath) &&
    !sourcePath.startsWith(`raw/${locale}/`) && item.sha256 === sha256))
    throw new Error(`${filename}: исходник совпадает со снимком другой локали; требуется локализованная съёмка.`);
}

export function verifyManifestSource(filename, source, capture) {
  if (!source || source.path !== filename) throw new Error(`${filename}: неверный источник манифеста.`);
  const { path, ...recorded } = source;
  // Pre-localization Russian manifests did not include the locale in sources.
  if (!Object.hasOwn(recorded, "locale") && capture?.locale === defaultLocale &&
      filename.startsWith("raw/") && !/^raw\/(?:ru-RU|en-US|kk-KZ)\//.test(filename))
    recorded.locale = defaultLocale;
  if (!isDeepStrictEqual(recorded, capture))
    throw new Error(`${filename}: происхождение изменилось после рендера; пересоберите материал.`);
}

export function entryPath(job) {
  return `${outputPrefix(job.locale)}${job.device}/${job.id}.${job.extension || "png"}`;
}

export function normalizeManifest(manifest) {
  // V1 predated locale-scoped output. Preserve its ready Russian files.
  if (manifest.schemaVersion === 1) {
    if (manifest.locale !== defaultLocale)
      throw new Error("Старый манифест поддерживается только для ru-RU.");
    return { ...manifest, entries: manifest.entries.map((entry) => ({ ...entry, locale: defaultLocale })) };
  }
  if (manifest.schemaVersion !== 2) throw new Error("Неизвестная схема manifest.json.");
  return manifest;
}
