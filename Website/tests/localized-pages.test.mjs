import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { entries, locales, pages, renderPage, requiredLocalizedLandingAssets, route } from "../i18n/pages.mjs";

const root = fileURLToPath(new URL("../", import.meta.url));
const origin = "https://malysh.dimensi.dev";
const docs = new Map(Object.keys(locales).flatMap((locale) =>
  pages.map((page) => [route(locale, page), renderPage(locale, page)]),
));

test("nine static pages keep clean paths, reciprocal alternates, and the current page in the language switcher", () => {
  assert.deepEqual(entries, [
    "index.html", "support.html", "privacy.html",
    "en/index.html", "en/support.html", "en/privacy.html",
    "kk/index.html", "kk/support.html", "kk/privacy.html",
  ]);
  for (const input of entries) assert.ok(existsSync(resolve(root, input)), input);
  for (const [locale, { lang, name, og }] of Object.entries(locales)) for (const page of pages) {
    const pathname = route(locale, page);
    const doc = docs.get(pathname);
    assert.ok(doc.includes(`<html lang="${lang}"`), pathname);
    assert.ok(doc.includes(`<meta property="og:locale" content="${og}">`), pathname);
    assert.ok(doc.includes(`<link rel="canonical" href="${origin + pathname}">`), pathname);
    assert.ok(doc.includes(`<meta property="og:url" content="${origin + pathname}">`), pathname);
    for (const tag of ["description", "og:title", "og:description"])
      assert.match(doc, new RegExp(`<meta (?:name|property)="${tag}" content="[^{}"]+">`), pathname);
    const completeDoc = renderPage(locale, page, () => true);
    for (const [, label] of completeDoc.matchAll(/(?:alt|aria-label)="([^"]*)"/g))
      assert.doesNotMatch(label, /[{}]/, pathname);
    assert.ok(doc.includes(`hreflang="x-default" href="${origin + route("ru", page)}"`), pathname);
    const switcher = doc.match(/<nav class="language-nav"[^>]*>.*?<\/nav>/)?.[0];
    for (const [other, config] of Object.entries(locales)) {
      const alternate = route(other, page);
      assert.ok(doc.includes(`hreflang="${other}" href="${origin + alternate}"`), pathname);
      assert.ok(switcher?.includes(`href="${alternate}" lang="${config.lang}" hreflang="${other}"`), pathname);
    }
    assert.ok(switcher.includes(`aria-current="page">${name}<`), pathname);
    assert.doesNotMatch(doc, /\{\{[^{}]+\}\}|\{(?:[0-9]+|br|\/?em|→|(?:text|asset|route|missing)\.[^{}]+)\}|http-equiv=["']refresh["']/,
      pathname);
  }
});

test("links, fragment targets and assets resolve; the support email and current safety advice stay visible", () => {
  for (const [pathname, doc] of docs) {
    for (const match of doc.matchAll(/\b(?:href|src)="(\/(?!\/)[^"]*|#[^"]+)"/g)) {
      const [link, hash] = match[1].split("#");
      const dest = link || pathname;
      if (!hash && !docs.has(dest)) {
        assert.ok(existsSync(resolve(root, "." + dest)) || existsSync(resolve(root, "public" + dest)), match[1]);
      } else {
        assert.ok(docs.has(dest), match[1]);
        if (hash) assert.ok(docs.get(dest).includes(`id="${hash}"`), pathname + ": " + match[1]);
      }
    }
    const cover = doc.match(/property="og:image" content="https:\/\/malysh\.dimensi\.dev([^"]+)"/)?.[1];
    assert.ok(cover && existsSync(resolve(root, "public" + cover)), pathname);
    if (pathname.endsWith("/support")) assert.match(doc, /mailto:support@dimensi\.dev/);
  }
});

test("English and Kazakh pages disclose temporary Russian screenshots without reusing the Russian Open Graph cover", () => {
  assert.match(docs.get("/"), /src="\/screens\/mom-diary\.webp"/);
  assert.match(docs.get("/"), /screens\/social-cover\.webp/);
  assert.doesNotMatch(docs.get("/"), /screens-language-note/);
  for (const locale of ["en", "kk"]) {
    const doc = renderPage(locale, "index", (path) => !path.includes(locales[locale].asset) && existsSync(resolve(root, path)));
    const copy = JSON.parse(readFileSync(resolve(root, `i18n/${locale}.json`), "utf8"));
    assert.ok(doc.includes('src="/screens/mom-diary.webp"'));
    assert.ok(doc.includes(`alt="${copy["index.alt.1"].replaceAll("'", "&#39;")}"`));
    assert.ok(doc.includes(`<p class="screens-language-note">${copy["index.russianScreensNote"]}</p>`));
    assert.match(doc, /screens\/social-neutral\.webp/);
    assert.doesNotMatch(doc, /\/screens\/social-cover\.webp/);
  }
  const en = readFileSync(resolve(root, "i18n/en.json"), "utf8");
  assert.doesNotMatch(en, /\p{Script=Cyrillic}/u);
});

test("complete localized groups take precedence; partial groups stay Russian rather than mixing interfaces", () => {
  const available = new Set([
    "screens/en-US/mom-diary.webp", "screens/en-US/dad-history.webp",
    "screens/en-US/care.webp", // localized statistics.webp is not ready
    "screens/care.webp", "screens/statistics.webp",
    "screens/en-US/watch-feeding.webp", "screens/en-US/watch-today.webp",
    "screens/watch-feeding.webp", "screens/watch-today.webp",
    "public/screens/en-US/social-cover.webp",
  ]);
  const html = renderPage("en", "index", (path) => available.has(path));
  assert.match(html, /src="\/screens\/en-US\/mom-diary\.webp"/);
  assert.match(html, /src="\/screens\/en-US\/watch-today\.webp"/);
  assert.match(html, /src="\/screens\/care\.webp"/);
  assert.match(html, /src="\/screens\/statistics\.webp"/);
  assert.match(html, /screens-language-note/);
  assert.match(html, /property="og:image" content="https:\/\/malysh\.dimensi\.dev\/screens\/en-US\/social-cover\.webp"/);
  assert.doesNotMatch(html, /hero-illustration|screens\/en-US\/care\.webp|src="\/screens\/watch-today\.webp"/);
  assert.match(html, /class="container section export-inner text-only"/);
  const onlyLocalized = renderPage("en", "index", (path) => path.includes("en-US") && available.has(path));
  assert.doesNotMatch(onlyLocalized, /screens-language-note|screens\/en-US\/care\.webp/);

  const notes = ["en", "kk"].map((locale) => {
    const assetRoot = `screens/${locales[locale].asset}`;
    const assets = requiredLocalizedLandingAssets();
    const completeUI = new Set(assets.map((asset) => `${assetRoot}/${asset}`));
    const illustrations = ["pro-diary.webp", "pro-schedule.webp"];
    const files = new Set([...completeUI, ...illustrations.map((asset) => `screens/${asset}`)]);
    const page = renderPage(locale, "index", (path) => files.has(path));
    for (const asset of assets) assert.ok(page.includes(`src="/${assetRoot}/${asset}"`), asset);
    for (const asset of illustrations) assert.ok(page.includes(`src="/screens/${asset}"`), asset);

    files.add(`${assetRoot}/${illustrations[0]}`);
    const partialPro = renderPage(locale, "index", (path) => files.has(path));
    for (const asset of illustrations) assert.ok(partialPro.includes(`src="/screens/${asset}"`), asset);
    assert.doesNotMatch(partialPro, new RegExp(`src="/${assetRoot}/pro-`));
    files.add(`${assetRoot}/${illustrations[1]}`);
    const completePro = renderPage(locale, "index", (path) => files.has(path));
    for (const asset of illustrations) assert.ok(completePro.includes(`src="/${assetRoot}/${asset}"`), asset);
    return [locale, /screens-language-note/.test(page), /screens-language-note/.test(partialPro)];
  });
  assert.deepEqual(notes, [["en", false, false], ["kk", false, false]]);
});
