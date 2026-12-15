import assert from "node:assert/strict";
import { test } from "node:test";

import { onRequest, receiveReviewUpload } from "../functions/api/app-review/diary.js";

const token = "local-test-token";
const tokenDigest = "c4570f4c7f05b36da265ba247ac31180aa168e7ed67e976319a6742681c770c7";
const defaults = {
  Authorization: `Bearer ${token}`,
  "Content-Type": "application/json",
  "X-Malysh-Delivery": "test",
};

function send({ method = "POST", headers = {}, body = '{"note":"Fictional"}' } = {}) {
  const request = new Request("https://example.test/api/app-review/diary", {
    method,
    headers: { ...defaults, ...headers },
    body: method === "POST" ? body : undefined,
    duplex: "half",
  });
  return receiveReviewUpload(request, tokenDigest);
}

test("review connection test and diary export get an empty 204 after the upload ends", async () => {
  for (const delivery of ["test", "diary"]) {
    const chunks = ['{"note":', '"Fictional"}'];
    const body = new ReadableStream({
      pull(controller) {
        if (chunks.length) controller.enqueue(new TextEncoder().encode(chunks.shift()));
        else controller.close();
      },
    });

    const response = await send({ headers: { "X-Malysh-Delivery": delivery }, body });
    assert.equal(chunks.length, 0);
    assert.equal(response.status, 204);
    assert.equal(response.headers.get("Cache-Control"), "no-store");
    assert.equal(await response.text(), "");
  }
});

test("receiver requires the review token, POST, and a recognized Malysh payload", async () => {
  const cases = [
    [{ headers: { Authorization: "" } }, 401],
    [{ headers: { Authorization: "Bearer wrong-test-token" } }, 401],
    [{ method: "GET" }, 405],
    [{ headers: { "Content-Type": "text/plain" } }, 415],
    [{ headers: { "X-Malysh-Delivery": "unknown" } }, 400],
    [{ body: "" }, 400],
    [{ headers: { "Content-Length": String(2 * 1024 * 1024 + 1) } }, 413],
    [{ body: new Uint8Array(2 * 1024 * 1024 + 1) }, 413],
  ];

  for (const [options, expectedStatus] of cases) {
    const response = await send(options);
    assert.equal(response.status, expectedStatus);
    assert.equal(await response.text(), "");
  }
});

test("the deployed handler rejects the local test token", async () => {
  const request = new Request("https://example.test/api/app-review/diary", {
    method: "POST",
    headers: defaults,
    body: "{}",
  });
  assert.equal((await onRequest({ request })).status, 401);
});
