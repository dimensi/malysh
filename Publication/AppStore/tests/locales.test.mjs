import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { test } from "node:test";
import { buildJobs } from "../studio/jobs.mjs";
import { jobKey, selectLocales, validateCopy } from "../studio/locales.mjs";
import { entryPath, jobFingerprint, normalizeManifest, prepareRenderJob, verifyCapture, verifyManifestSource, verifyRenderedJob } from "../studio/provenance.mjs";
import { renderHTML } from "../studio/template.mjs";
import { galleryHTML } from "../studio/gallery-template.mjs";
import { missingGlyphs } from "../studio/font-coverage.mjs";
import { siteArtifactName, siteWidgetArtifacts } from "../studio/site-artifacts.mjs";
import { requiredLocalizedLandingAssets, renderPage } from "../../../Website/i18n/pages.mjs";

const read = (file) => readFileSync(new URL(`../${file}`, import.meta.url));
const json = (file) => JSON.parse(read(file));
const catalog = json("studio/catalog.json");
const frames = Object.fromEntries(
  ["iphone", "iphone-silver", "watch"].map((name) => [name, { width: 1200, height: 2200, file: "fixture.png", screen: { x: 0, y: 0, width: 1200, height: 2200, radius: 0 } }]),
);

test("LOC-P: locale isolates every job and source without moving existing Russian links", () => {
  const locales = selectLocales("all");
  const jobs = locales.flatMap((locale) => buildJobs(catalog, frames, locale));
  assert.equal(jobs.filter((job) => job.locale === "ru-RU").length, 56);
  assert.equal(jobs.filter((job) => job.locale === "en-US").length, 56);
  assert.equal(jobs.filter((job) => job.locale === "kk-KZ").length, 17);
  assert.equal(new Set(jobs.map(jobKey)).size, jobs.length);
  for (const job of jobs) {
    if (job.locale === "ru-RU") {
      assert.ok(entryPath(job).startsWith(job.device + "/"));
    } else {
      assert.ok(entryPath(job).startsWith(job.locale + "/"));
      assert.ok(job.sources?.every((path) => path.startsWith(`raw/${job.locale}/`)) ?? job.artwork);
      assert.equal(job.optional === true, false);
    }
    if (job.locale === "kk-KZ") assert.equal(job.device, "site");
  }
  const findCover = (locale) => jobs.find((job) => job.locale === locale && job.id === "social-cover");
  const en = findCover("en-US"), kk = findCover("kk-KZ");
  assert.match(renderHTML(en, frames, catalog.font), /<html lang="en-US">/);
  assert.match(renderHTML(kk, frames, catalog.font), /<html lang="kk-Cyrl">/);
  assert.match(galleryHTML({ release: "test", locales, entries: [] }), /id="locale-filter"/);
  assert.throws(() => selectLocales("kk-Cyrl"), /Неизвестная локаль/);
});

test("LOC-P: incomplete copy and accidental Russian text cannot pass English validation", () => {
  const reference = json("studio/locales/ru-RU.json");
  const en = json("studio/locales/en-US.json");
  assert.doesNotThrow(() => validateCopy(catalog, reference, en, "en-US"));
  const bad = structuredClone(en);
  bad.copy["slides/01-together"].title = "One diary\nдля двоих";
  assert.throws(() => validateCopy(catalog, reference, bad, "en-US"), /slides\/01-together/);
  delete en.copy["slides/04-live-activities"].caption;
  assert.throws(() => validateCopy(catalog, reference, en, "en-US"), /slides\/04-live-activities/);
});

test("LOC-P: localized provenance rejects Russian substitutes and stale digests while preserving legacy Russian entries", () => {
  const meta = { width: 8, height: 10 };
  const raw = "raw/en-US/01-today.png";
  const verified = { locale: "en-US", release: "reviewed", commit: "a".repeat(40),
    device: "iPhone", runtime: "iOS", scene: "01-today", method: "native simulator screenshot",
    fixture: "capture/Fixture.swift", syntheticData: true, exportedAt: "2026-12-23T00:00:00Z",
    sha256: "b".repeat(64), dimensions: [8, 10] };
  assert.doesNotThrow(() => verifyCapture("en-US", raw, verified, meta, verified.sha256));
  for (const [path, capture, info, hash] of [
    ["raw/01-today.png", verified, meta, verified.sha256],
    [raw, undefined, meta, verified.sha256],
    [raw, { ...verified, locale: "ru-RU" }, meta, verified.sha256],
    [raw, verified, { width: 9, height: 10 }, verified.sha256],
    [raw, verified, meta, "unexpected"],
    [raw, { ...verified, commit: "0123456" }, meta, verified.sha256],
    [raw, { ...verified, device: "" }, meta, verified.sha256],
    [raw, { ...verified, scene: "other" }, meta, verified.sha256],
  ]) assert.throws(() => verifyCapture("en-US", path, capture, info, hash), /локализованная съёмка|размерам|изменён/);
  assert.throws(() => verifyCapture("ru-RU", "raw/01-today.png", undefined, meta, verified.sha256));
  assert.throws(() => verifyCapture("en-US", raw, verified, meta, verified.sha256,
    { "raw/01-today.png": { sha256: verified.sha256 } }), /русским снимком/);
  assert.throws(() => verifyCapture("en-US", raw, verified, meta, verified.sha256,
    { "raw/kk-KZ/01-today.png": { sha256: verified.sha256 } }), /локализован/);
  const recorded = { path: raw, ...verified };
  assert.doesNotThrow(() => verifyManifestSource(raw, recorded, verified));
  assert.throws(() => verifyManifestSource(raw, recorded, { ...verified, commit: "c".repeat(40) }));
  assert.throws(() => verifyManifestSource(raw, recorded, { ...verified, device: "other" }));
  const historical = { path: "raw/01-today.png", sha256: verified.sha256 };
  assert.doesNotThrow(() => verifyManifestSource(historical.path, historical, {
    locale: "ru-RU", sha256: verified.sha256,
  }));
  const legacy = normalizeManifest({ schemaVersion: 1, locale: "ru-RU", entries: [{ path: "site/gallery.webp" }] });
  assert.deepEqual(legacy.entries, [{ locale: "ru-RU", path: "site/gallery.webp" }]);
  const job = { locale: "en-US", description: "First translation" };
  const entry = { path: "en-US/site/cover.webp", jobFingerprint: jobFingerprint(job) };
  assert.doesNotThrow(() => verifyRenderedJob(job, entry));
  assert.throws(() => verifyRenderedJob({ ...job, description: "Revised translation" }, entry), /перевод изменились/);
  const document = { ...job, layout: "document", width: 1200, height: 1697 };
  const prepared = prepareRenderJob(document, { width: 1191, height: 1684 });
  assert.equal(prepared.renderJob.width, 1191);
  assert.doesNotThrow(() => verifyRenderedJob(document, { jobFingerprint: prepared.fingerprint }));
});

test("LOC-P: bundled font stack covers all Kazakh milestone letters without system fallback", () => {
  const alphabet = "әғқңөұүһіӘҒҚҢӨҰҮҺІ";
  const uncovered = missingGlyphs(read("assets/fonts/manrope.ttf"), alphabet);
  assert.ok(uncovered.length > 0, "fixture must exercise the bundled fallback");
  for (const weight of ["regular", "bold"])
    assert.deepEqual(missingGlyphs(read(`assets/fonts/malysh-kazakh-${weight}.ttf`), uncovered), []);
});


test("LOC-P / LOC-W: studio export paths unlock localized website groups without Russian assets", () => {
  for (const [websiteLocale, locale] of [["en", "en-US"], ["kk", "kk-KZ"]]) {
    const jobs = buildJobs(catalog, frames, locale).filter((job) => job.device === "site");
    const files = new Set([
      ...jobs.map(siteArtifactName),
      ...siteWidgetArtifacts(catalog, locale).map(({ name }) => name),
    ]);
    const html = renderPage(websiteLocale, "index", (name) => files.has(name));
    for (const name of requiredLocalizedLandingAssets()) {
      const path = `screens/${locale}/${name}`;
      assert.ok(files.has(path), `studio does not export ${path}`);
      assert.ok(html.includes(`/${path}`), `website does not display ${path}`);
    }
    assert.match(html, new RegExp(`/screens/${locale}/social-cover\\.webp`));
    assert.doesNotMatch(html, /src="\/screens\/(mom-diary|widget-light)\.webp/);
  }
});
