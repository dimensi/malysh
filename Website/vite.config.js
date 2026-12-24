import { defineConfig } from "vite-plus";
import { entries, renderPage } from "./i18n/pages.mjs";

export default defineConfig({
  plugins: [{
    name: "malysh-static-locales",
    transformIndexHtml: {
      order: "pre",
      handler(_html, context) {
        const match = context.path.match(/^\/(?:(en|kk)\/)?(index|support|privacy)\.html$/);
        if (match) return renderPage(match[1] ?? "ru", match[2]);
      },
    },
  }],
  build: {
    assetsInlineLimit: 0,
    rolldownOptions: { input: entries },
  },
});
