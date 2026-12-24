import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const origin = "https://malysh.dimensi.dev";
export const locales = Object.freeze({
  ru: { lang: "ru", name: "Русский", og: "ru_RU", storeURL: "https://apps.apple.com/ru/app/%D0%BC%D0%B0%D0%BB%D1%8B%D1%88-%D0%B4%D0%BD%D0%B5%D0%B2%D0%BD%D0%B8%D0%BA-%D0%BC%D0%BB%D0%B0%D0%B4%D0%B5%D0%BD%D1%86%D0%B0/id6830627364", asset: "", nav: "Язык сайта", review: "source" },
  en: { lang: "en-US", name: "English", og: "en_US", storeURL: "https://apps.apple.com/app/id6830627364", asset: "en-US", nav: "Website language", review: "needs_review" },
  kk: { lang: "kk-Cyrl", name: "Қазақша", og: "kk_KZ", storeURL: "https://apps.apple.com/app/id6830627364", asset: "kk-KZ", nav: "Сайт тілі", review: "needs_review" },
});
export const pages = ["index", "support", "privacy"];
export const entries = Object.keys(locales).flatMap((locale) =>
  pages.map((page) => `${locale === "ru" ? "" : locale + "/"}${page}.html`),
);
export function route(locale, page) {
  return `${locale === "ru" ? "/" : "/" + locale + "/"}${page === "index" ? "" : page}`;
}

const read = (file) => readFileSync(resolve(root, file), "utf8");
const json = (file) => JSON.parse(read(file));
const escape = (value) => value.replace(/[&<>"']/g, (char) =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[char],
);
const tags = { br: "<br>", em: "<span>", "/em": "</span>", "→": '<span aria-hidden="true">↗</span>' };
const tokens = (value) => [...value.matchAll(/\{([^{}]+)\}/g)].map((match) => match[1]).join(",");

function catalog(locale) {
  const source = json("i18n/ru.json");
  const strings = locale === "ru" ? source : json(`i18n/${locale}.json`);
  const missing = Object.keys(source).filter((key) => (
    typeof strings[key] !== "string" || !strings[key].trim() ||
    tokens(strings[key]) !== tokens(source[key])
  ));
  const extra = Object.keys(strings).filter((key) => !Object.hasOwn(source, key));
  if (missing.length || extra.length)
    throw new Error(`${locale}: invalid translations: ${[...missing, ...extra].join(", ")}`);
  return strings;
}

const blocks = /<!-- screenshots:(\w+) -->([\s\S]*?)<!-- \/screenshots -->/g;
const screenshotAssets = (template) => [...template.matchAll(blocks)]
  .filter(([, group]) => group !== "any")
  .map(([, group, block]) => [
    group, [...block.matchAll(/\{\{asset\.([^{}]+)\}\}/g)].map((match) => match[1]),
  ]);
const localizedScreenGroup = (group) => group !== "export";

export function requiredLocalizedLandingAssets() {
  return screenshotAssets(read("templates/index.html"))
    .filter(([group]) => localizedScreenGroup(group))
    .flatMap(([, assets]) => assets);
}

export function renderPage(locale, page, assetExists = (file) => existsSync(resolve(root, file))) {
  const config = locales[locale];
  if (!config || !pages.includes(page)) throw new Error(`Unknown page: ${locale}/${page}`);
  const strings = catalog(locale);
  const inline = json(`templates/${page}.tokens.json`);
  let template = read(`templates/${page}.html`);
  const assetRoot = config.asset ? `screens/${config.asset}` : "screens";
  const screenshotGroups = new Map(screenshotAssets(template).map(([group, assets]) => {
    const complete = (directory) => assets.length > 0 && assets.every(
      (asset) => assetExists(`${directory}/${asset}`),
    );
    const directory = complete(assetRoot) ? assetRoot :
      config.asset && complete("screens") ? "screens" : null;
    return [group, directory];
  }));
  const usesRussianScreens = config.asset && [...screenshotGroups].some(
    ([group, directory]) => localizedScreenGroup(group) && directory === "screens",
  );
  screenshotGroups.set("any", [...screenshotGroups.values()].some(Boolean));
  template = template.replace(blocks, (_, group, content) => {
    const directory = screenshotGroups.get(group);
    if (!directory) return "";
    return content.replace(/\{\{asset\.([^{}]+)\}\}/g, (_, filename) => `/${directory}/${filename}`);
  });
  template = template.replace("{{russianScreensNote}}", usesRussianScreens ?
    '<p class="screens-language-note">{{text.index.russianScreensNote}}</p>' : "");
  const cover = !config.asset ? "screens/social-cover.webp" :
    assetExists(`public/${assetRoot}/social-cover.webp`) ?
      `${assetRoot}/social-cover.webp` : "screens/social-neutral.webp";
  const desc = strings[page + ".meta.1"];
  const title = strings[page + ".title.1"];
  const url = origin + route(locale, page);
  const languageSwitcher = `<nav class="language-nav" aria-label="${escape(config.nav)}">` +
    Object.entries(locales).map(([code, target]) => (
      `<a href="${route(code, page)}" lang="${target.lang}" hreflang="${code}"${locale === code ? ' aria-current="page"' : ""}>${target.name}</a>`
    )).join("") + "</nav>";
  const seo = [
    `<link rel="canonical" href="${url}">`,
    ...[...Object.keys(locales), "x-default"].map((code) => (
      `<link rel="alternate" hreflang="${code}" href="${origin + route(code === "x-default" ? "ru" : code, page)}">`
    )),
    '<meta property="og:type" content="website">',
    `<meta property="og:locale" content="${config.og}">`,
    ...Object.keys(locales).filter((key) => key !== locale).map((key) => (
      `<meta property="og:locale:alternate" content="${locales[key].og}">`
    )),
    `<meta property="og:url" content="${url}">`,
    `<meta property="og:image" content="${origin}/${cover}">`,
    '<meta property="og:image:width" content="1200">',
    '<meta property="og:image:height" content="630">',
    `<meta property="og:image:alt" content="${escape(title)}">`,
    ...(page !== "index" ? [
      `<meta property="og:title" content="${escape(title)}">`,
      `<meta property="og:description" content="${escape(desc)}">`,
    ] : []),
  ].join("\n  ");
  const all = { lang: config.lang, review: config.review, seo, languageSwitcher,
    neutralArt: screenshotGroups.get("hero") ? "" : '<div class="hero-illustration" aria-hidden="true"><img src="/brand.png" width="144" height="144" alt=""></div>',
    store: config.storeURL };
  const result = template.replace(/\{\{([^{}]+)\}\}/g, (_, name) => {
    if (name.startsWith("text.")) {
      const key = name.slice(5);
      if (!Object.hasOwn(strings, key)) throw new Error(`Missing translation: ${key}`);
      return escape(strings[key]).replace(/\{([^{}]+)\}/g, (_, token) => {
        if (Object.hasOwn(tags, token)) return tags[token];
        const fragment = inline[key]?.[Number(token) - 1];
        if (!fragment) throw new Error(`Invalid inline token: ${key} {${token}}`);
        return fragment;
      });
    }
    if (name.startsWith("missing.")) return screenshotGroups.get(name.slice(8)) ? "" : "text-only";
    if (name.startsWith("route.")) return route(locale, name.slice(6));
    if (!Object.hasOwn(all, name)) throw new Error(`Unknown template key: ${name}`);
    return all[name];
  }).replace(/\{\{route\.(index|support|privacy)\}\}/g, (_, target) => route(locale, target));
  const leaked = result.match(/\{\{[^{}]+\}\}|\{(?:text|asset|route|missing)\.[^{}]+\}/);
  if (leaked) throw new Error(`Unresolved template placeholder in ${locale}/${page}: ${leaked[0]}`);
  return result;
}
