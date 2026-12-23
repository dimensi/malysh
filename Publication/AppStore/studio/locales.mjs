import { readFileSync } from "node:fs";

export const defaultLocale = "ru-RU";
export const localeInfo = Object.freeze({
  "ru-RU": { lang: "ru", appStore: true },
  "en-US": { lang: "en-US", appStore: true },
  "kk-KZ": { lang: "kk-Cyrl", appStore: false },
});
export const locales = Object.keys(localeInfo);
const fields = new Set(["title", "description", "caption"]);

export function selectLocales(value = defaultLocale) {
  if (value === "all") return [...locales];
  if (!Object.hasOwn(localeInfo, value))
    throw new Error(`Неизвестная локаль: ${value}. Выберите ${locales.join(", ")} или all.`);
  return [value];
}

function readLocale(locale) {
  return JSON.parse(readFileSync(new URL(`locales/${locale}.json`, import.meta.url), "utf8"));
}

function expectedCopy(catalog) {
  const keys = new Map();
  for (const group of ["slides", "watchSlides", "duoSlides"]) {
    for (const item of catalog[group]) {
      keys.set(`${group}/${item.id}`, group === "watchSlides" ? ["title"] : ["title", "description"]);
      if (item.outer)
        keys.set(`duoOuter/${item.id}`, ["title", "description"]);
    }
  }
  keys.set("creative/02-search-results", ["title", "description"]);
  keys.set("social/cover", ["title", "description"]);
  return keys;
}

export function validateCopy(catalog, reference, data, locale) {
  const expected = expectedCopy(catalog);
  const copy = data?.copy;
  if (!copy || typeof copy !== "object" ||
      Object.keys(copy).length !== expected.size)
    throw new Error(`${locale}: неполный каталог текстов.`);
  if (locale === "kk-KZ" && !["needs_review", "reviewed"].includes(data.review))
    throw new Error("kk-KZ: должен быть указан статус вычитки.");
  for (const [key, required] of expected) {
    const entry = copy[key];
    const referenceEntry = reference?.copy?.[key];
    if (!entry || !referenceEntry ||
        !required.every((field) => Object.hasOwn(entry, field)) ||
        Object.keys(entry).length !== Object.keys(referenceEntry).length ||
        Object.entries(entry).some(([field, value]) =>
          !fields.has(field) || !Object.hasOwn(referenceEntry, field) ||
          typeof value !== "string" || !value.trim() ||
          (locale === "en-US" && /\p{Script=Cyrillic}/u.test(value))))
      throw new Error(`${locale}: некорректный или неполный текст ${key}.`);
  }
  return copy;
}

export function loadCopy(catalog, locale) {
  selectLocales(locale);
  const reference = readLocale(defaultLocale);
  return validateCopy(catalog, reference, locale === defaultLocale ? reference : readLocale(locale), locale);
}

export function sourcePath(filename, locale) {
  if (typeof filename !== "string" || !filename.startsWith("raw/") ||
      filename.split("/").some((part) => !part || part === "." || part === ".."))
    throw new Error(`Некорректный путь источника: ${filename}.`);
  return locale === defaultLocale ? filename : `raw/${locale}/${filename.slice(4)}`;
}

// Keep the Russian paths so old links and already-rendered assets survive.
export const outputPrefix = (locale) => locale === defaultLocale ? "" : `${locale}/`;
export const jobKey = ({ locale = defaultLocale, device, id }) => `${locale}/${device}/${id}`;
