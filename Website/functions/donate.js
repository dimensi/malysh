export function onRequest({ request }) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
  }

  return new Response(null, {
    status: 302,
    headers: {
      Location: "https://t.tb.ru/pm_short/a8qR48lNWC",
      "Cache-Control": "no-store",
      "Referrer-Policy": "no-referrer",
    },
  });
}
