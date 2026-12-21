import { defaultLocale, loadCopy, localeInfo, sourcePath } from "./locales.mjs";

export function buildJobs(catalog, frames, locale = defaultLocale) {
  const copy = loadCopy(catalog, locale);
  const info = localeInfo[locale];
  const source = (key) => sourcePath(catalog.sources[key], locale);
  const text = (group, id) => copy[`${group}/${id}`];
  const jobs = [];
  const sources = (slide) => slide.screens.map(source);
  for (const [device, width, height] of [
    ["iphone-medium", 1206, 2622],
    ["iphone-large", 1320, 2868],
  ]) {
    for (const slide of catalog.slides)
      jobs.push({
        ...slide,
        ...text("slides", slide.id),
        device,
        width,
        height,
        kind: "iphone",
        sources: sources(slide),
      });
  }
  for (const slide of catalog.watchSlides)
    jobs.push({
      ...slide,
      ...text("watchSlides", slide.id),
      device: "watch",
      width: 422,
      height: 514,
      kind: "watch",
      layout: "watch",
      frame: "watch",
      sources: sources(slide),
    });
  for (const [device, width, height] of [
    ["duo-outer", 1398, 2034],
    ["duo-inner", 2853, 2007],
  ]) {
    for (const { outer, ...base } of catalog.duoSlides) {
      const slide = device === "duo-outer" && outer ? outer : base;
      jobs.push({
        ...slide,
        ...text(slide === outer ? "duoOuter" : "duoSlides", base.id),
        device,
        width,
        height,
        kind: "duo",
        layout: slide.layout || "single",
        frame: device,
        optional: device === "duo-inner" && locale === defaultLocale,
        sources: slide.screens ? sources(slide) : [sourcePath(`raw/${device}/${slide.filename}`, locale)],
      });
    }
  }
  for (const [id, key] of Object.entries(catalog.site)) {
    const frame = key.startsWith("watch")
      ? "watch"
      : id === "dad-history"
        ? "iphone-silver"
        : "iphone";
    const geometry = frames[frame];
    const width = key === "pdf" ? 1200 : Math.min(1600, geometry.width);
    const height =
      key === "pdf"
        ? 1697
        : Math.round((width * geometry.height) / geometry.width);
    jobs.push({
      id,
      device: "site",
      width,
      height,
      kind: "site",
      layout: key === "pdf" ? "document" : "single",
      frame,
      sources: [source(key)],
      extension: "webp",
      transparent: key !== "pdf",
    });
  }
  jobs.push({
    id: "01-header",
    device: "creative",
    width: 3840,
    height: 1646,
    kind: "header",
    layout: "illustration",
    artwork: {
      path: "assets/illustrations/header-bear-cradle.png",
      kind: "generated-illustration",
    },
  });
  jobs.push({
    id: "02-search-results",
    device: "creative",
    width: 1920,
    height: 1280,
    kind: "search",
    layout: "search",
    tone: "cream",
    ...text("creative", "02-search-results"),
    sources: [source("today"), source("watchDiary")],
  });
  jobs.push({
    id: "social-cover",
    device: "site",
    width: 1200,
    height: 630,
    kind: "creative",
    layout: "family",
    tone: "lilac",
    ...text("social", "cover"),
    sources: [source("today"), source("family")],
    extension: "webp",
  });
  for (const [id, width, height] of [
    ["01-cover", 1600, 900],
    ["02-feed", 1080, 1350],
    ["03-story", 1080, 1920],
  ]) {
    jobs.push({
      id,
      device: "social",
      width,
      height,
      kind: id === "01-cover" ? "creative" : "social",
      layout: "family",
      tone: "lilac",
      ...text("social", "cover"),
      sources: [source("today"), source("family")],
    });
  }
  return jobs
    .filter((job) => info.appStore || job.device === "site")
    .map((job) => ({ ...job, locale, lang: info.lang }));
}

export function jobFrames(job) {
  if (["document", "illustration", "widgets"].includes(job.layout)) return [];
  if (job.layout === "watch") return ["watch"];
  if (job.layout === "family") return ["iphone", "iphone-silver"];
  if (job.layout === "search") return ["iphone", "watch"];
  return [job.frame || "iphone"];
}
