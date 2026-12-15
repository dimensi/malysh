const reviewTokenDigest = "8b3bcd473a1af9e0fc48533ebd0a0ad0a1f23336db1685a6ad206288ac8d6b36";
const maxBodyBytes = 2 * 1024 * 1024;

function reply(status, headers = {}) {
  return new Response(null, {
    status,
    headers: { "Cache-Control": "no-store", ...headers },
  });
}

async function authorized(authorization, expectedDigest) {
  const bearer = /^Bearer ([A-Za-z0-9_-]{1,128})$/i.exec(authorization ?? "");
  if (!bearer) return false;

  const input = new TextEncoder().encode(bearer[1]);
  const digest = await crypto.subtle.digest("SHA-256", input);
  const actualDigest = Array.from(new Uint8Array(digest), (byte) =>
    byte.toString(16).padStart(2, "0"),
  ).join("");
  let difference = 0;
  for (let index = 0; index < expectedDigest.length; index += 1) {
    difference |= actualDigest.charCodeAt(index) ^ expectedDigest.charCodeAt(index);
  }
  return difference === 0;
}

export function onRequest({ request }) {
  return receiveReviewUpload(request, reviewTokenDigest);
}

export async function receiveReviewUpload(request, tokenDigest) {
  if (request.method !== "POST") return reply(405, { Allow: "POST" });
  if (!await authorized(request.headers.get("Authorization"), tokenDigest)) {
    return reply(401, { "WWW-Authenticate": "Bearer" });
  }

  const type = request.headers.get("Content-Type")?.split(";")[0].trim().toLowerCase();
  const delivery = request.headers.get("X-Malysh-Delivery");
  if (type !== "application/json") return reply(415);
  if (!request.body || (delivery !== "test" && delivery !== "diary")) return reply(400);
  if (Number(request.headers.get("Content-Length")) > maxBodyBytes) return reply(413);

  const body = request.body.getReader();
  let received = 0;
  try {
    while (true) {
      const { done, value } = await body.read();
      if (done) break;

      received += value.byteLength;
      if (received > maxBodyBytes) {
        await body.cancel();
        return reply(413);
      }
    }
  } catch {
    return reply(400);
  } finally {
    body.releaseLock();
  }

  return reply(received > 0 ? 204 : 400);
}
