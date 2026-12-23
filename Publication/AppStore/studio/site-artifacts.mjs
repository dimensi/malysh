import path from "node:path";
import { defaultLocale, sourcePath } from "./locales.mjs";
import { entryPath } from "./provenance.mjs";

const localeDirectory = (locale) => locale === defaultLocale ? "" : locale;

export function siteArtifactName(job) {
  return path.posix.join(job.id === "social-cover" ? "public/screens" : "screens",
    localeDirectory(job.locale), path.posix.basename(entryPath(job)));
}

export function siteWidgetArtifacts(catalog, locale) {
  const keys = ["widgetNow", "widgetFeeding", "widgetSleep"];
  if (locale !== defaultLocale) keys.push("widgetLight", "widgetDark");
  return keys.map((key) => {
    const input = sourcePath(catalog.sources[key], locale);
    const filename = path.posix.basename(input, path.posix.extname(input)) + ".webp";
    return { input, name: path.posix.join("screens", localeDirectory(locale), filename) };
  });
}
