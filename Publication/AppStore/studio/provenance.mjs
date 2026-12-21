import { defaultLocale, outputPrefix } from "./locales.mjs";

export function verifyCapture(locale, filename, capture, metadata, sha256) {
  if (locale !== defaultLocale &&
      (!filename.startsWith(`raw/${locale}/`) || capture?.locale !== locale ||
       !capture.sha256 || !Array.isArray(capture.dimensions) ||
       capture.dimensions.length !== 2 || !/^[a-f0-9]{7,40}$/i.test(capture.commit ?? "")))
    throw new Error(`${filename}: требуется подлинная локализованная съёмка ${locale} с locale, commit, SHA-256 и размерами (capture/provenance.json).`);
  if (capture?.locale && capture.locale !== locale)
    throw new Error(`${filename}: локаль provenance не совпадает с ${locale}.`);
  if (capture?.dimensions &&
      (capture.dimensions[0] !== metadata.width || capture.dimensions[1] !== metadata.height))
    throw new Error(`${filename}: ${metadata.width}×${metadata.height} не соответствует размерам из capture/provenance.json.`);
  if (capture?.sha256 && capture.sha256 !== sha256)
    throw new Error(`${filename}: снимок изменён после записи provenance. Обновите capture/provenance.json.`);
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
