import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { entries, locales, pages, renderPage, route } from "../i18n/pages.mjs";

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

test("foreign-language landing pages never reuse Russian UI or the Russian Open Graph art", () => {
  assert.match(docs.get("/"), /src="\/screens\/mom-diary\.webp"/);
  assert.match(docs.get("/"), /screens\/social-cover\.webp/);
  for (const locale of ["en", "kk"]) {
    const doc = docs.get(route(locale, "index"));
    assert.doesNotMatch(doc, /src="\/screens\/[^"/]+\.webp"/);
    assert.doesNotMatch(doc, /\/screens\/social-cover\.webp/);
    assert.ok(doc.includes("hero-illustration") || doc.includes(`/screens/${locales[locale].asset}/mom-diary.webp`));
  }
  const en = readFileSync(resolve(root, "i18n/en.json"), "utf8");
  assert.doesNotMatch(en, /\p{Script=Cyrillic}/u);
});

test("a captured section is shown even when optional sections are pending; a partial group has no broken images", () => {
  // Studio exports the same filenames to a locale directory. These are
  // existence fixtures only: no Russian or fabricated captures are published.
  const available = new Set([
    "screens/en-US/mom-diary.webp", "screens/en-US/dad-history.webp",
    "screens/en-US/care.webp", // statistics.webp is not ready
    "screens/en-US/watch-feeding.webp", "screens/en-US/watch-today.webp",
    "public/screens/en-US/social-cover.webp",
  ]);
  const html = renderPage("en", "index", (path) => available.has(path));
  assert.match(html, /src="\/screens\/en-US\/mom-diary\.webp"/);
  assert.match(html, /src="\/screens\/en-US\/watch-today\.webp"/);
  assert.match(html, /property="og:image" content="https:\/\/malysh\.dimensi\.dev\/screens\/en-US\/social-cover\.webp"/);
  assert.doesNotMatch(html, /hero-illustration|screens\/(?:en-US\/)?(?:care|statistics|pro-diary|pro-schedule)\.webp/);
  assert.match(html, /class="container section export-inner text-only"/);
});
