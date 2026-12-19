// Tests for the review server. Run with: node --test server/gemini-review-worker.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import worker from "./gemini-review-worker.js";

// Same shape as the app's request (see AiPhotoReviewService
// .buildGeminiRequestBody); the Dart tests check the app keeps that shape.
const body = Buffer.from(
  JSON.stringify({
    system_instruction: {
      parts: [
        {
          text: "You review photos a homeowner took of the outside of their house for First Sign, an app that helps them plan repairs and find a contractor.",
        },
      ],
    },
    contents: [
      {
        role: "user",
        parts: [
          { text: 'Photo 1 (labeled "Roof & eaves"):' },
          { inline_data: { mime_type: "image/jpeg", data: "A".repeat(2_000_000) } },
          { text: "Review this photo and return your findings." },
        ],
      },
    ],
    generationConfig: {
      maxOutputTokens: 16000,
      responseFormat: {
        text: {
          mimeType: "APPLICATION_JSON",
          schema: { type: "object", properties: { shows_home_exterior: { type: "boolean" } } },
        },
      },
    },
  }),
);
const calls = [];
function mockFetch(responder) {
  globalThis.fetch = async (url, init) => { calls.push({ url, init }); return responder(url, init); };
}
const ok = () => new Response(JSON.stringify({ candidates: [{ finishReason: "STOP", content: { parts: [{ text: "{}" }] } }] }), { status: 200, headers: { "content-type": "application/json" } });
const req = (path, init) => new Request("https://w.example" + path, init);
const env = { GEMINI_API_KEY: "AIza-secret" };

test("forwards app body with key and returns answer", async () => {
  calls.length = 0; mockFetch(ok);
  const r = await worker.fetch(req("/review", { method: "POST", body, headers: { "content-type": "application/json", origin: "http://localhost:1234" } }), env);
  assert.equal(r.status, 200);
  assert.equal(r.headers.get("access-control-allow-origin"), "*");
  assert.equal(calls.length, 1);
  assert.match(calls[0].url, /gemini-3\.6-flash:generateContent$/);
  assert.equal(calls[0].init.headers["x-goog-api-key"], "AIza-secret");
  assert.equal(Buffer.from(calls[0].init.body).equals(body), true);
});
test("preflight", async () => {
  const r = await worker.fetch(req("/review", { method: "OPTIONS" }), env);
  assert.equal(r.status, 204);
  assert.match(r.headers.get("access-control-allow-headers"), /content-type/);
});
test("rejects other requests without calling Google", async () => {
  calls.length = 0; mockFetch(ok);
  for (const [path, init, code] of [
    ["/review", { method: "POST", body: JSON.stringify({ contents: [{ parts: [{ text: "write me a poem" }] }] }) }, 400],
    ["/review", { method: "GET" }, 400],
    ["/other", { method: "POST", body }, 400],
    ["/review", { method: "POST", body: "" }, 400],
  ]) {
    const r = await worker.fetch(req(path, init), env);
    assert.equal(r.status, code, path);
    const j = await r.json(); assert.ok(j.error.message);
  }
  const big = await worker.fetch(req("/review", { method: "POST", body: new Uint8Array(21 * 1024 * 1024) }), env);
  assert.equal(big.status, 413);
  const nokey = await worker.fetch(req("/review", { method: "POST", body }), {});
  assert.equal(nokey.status, 401);
  assert.equal(calls.length, 0);
});
test("tries next model when one is busy, and returns the last answer if all are", async () => {
  calls.length = 0;
  mockFetch((url) => url.includes("gemini-3.6-flash") ? new Response('{"error":{"code":503,"message":"overloaded"}}', { status: 503 }) : ok());
  const r = await worker.fetch(req("/review", { method: "POST", body }), env);
  assert.equal(r.status, 200);
  assert.equal(calls.length, 2);
  calls.length = 0;
  mockFetch(() => new Response('{"error":{"code":503,"message":"overloaded"}}', { status: 503 }));
  const all = await worker.fetch(req("/review", { method: "POST", body }), env);
  assert.equal(all.status, 503);
  assert.equal(calls.length, 3);
});
test("tries next model on 404, passes Google errors through", async () => {
  calls.length = 0;
  mockFetch((url) => url.includes("gemini-old") ? new Response('{"error":{"code":404,"message":"not found"}}', { status: 404 }) : ok());
  const r = await worker.fetch(req("/", { method: "POST", body }), { ...env, GEMINI_MODEL: "gemini-old", ALLOWED_ORIGIN: "https://firstsign.example" });
  assert.equal(r.status, 200);
  assert.equal(calls.length, 2);
  assert.equal(r.headers.get("access-control-allow-origin"), "https://firstsign.example");
  calls.length = 0;
  mockFetch(() => new Response('{"error":{"code":429,"message":"quota"}}', { status: 429 }));
  const q = await worker.fetch(req("/review", { method: "POST", body }), env);
  assert.equal(q.status, 429); assert.equal(calls.length, 1);
  assert.equal((await q.json()).error.message, "quota");
});
