// First Sign review server for Cloudflare Workers.
//
// The app sends its photo check here instead of to Google. This worker adds
// the Gemini key (kept as a Cloudflare secret, never in the app) and passes
// the request on to Gemini, then returns Gemini's answer unchanged.
//
// Setup (all in the Cloudflare dashboard, see docs/AI_PHOTO_REVIEW_SETUP.md):
//   1. Create a Worker and paste this whole file over its code. Deploy.
//   2. Settings > Variables and Secrets > Add, type Secret,
//      name GEMINI_API_KEY, value = your Gemini key.
//   3. In the app's formspree.env.json set
//      "AI_PHOTO_REVIEW_URL": "https://<your-worker>.workers.dev/review",
//      "AI_PHOTO_REVIEW_PROVIDER": "gemini", and "GEMINI_API_KEY": "".
//
// Optional settings (Variables and Secrets, type Text):
//   GEMINI_MODEL    Gemini model to use. Default: gemini-3.6-flash.
//   ALLOWED_ORIGIN  Web address allowed to call this from a browser, for
//                   example https://firstsign.example. Default: any site.
//                   Phone and desktop apps are not affected by this.

const GEMINI_API_BASE =
  "https://generativelanguage.googleapis.com/v1beta/models";

// Tried in order when Google says a model isn't found (models are retired
// over time). Matches the app's own list.
const FALLBACK_MODELS = [
  "gemini-3.6-flash",
  "gemini-3.8-flash",
  "gemini-3.5-flash",
];

// The app sends at most 8 photos of up to 1.5 MB each (about 16 MB once
// encoded). Gemini's own limit for photos sent this way is 20 MB.
const MAX_BODY_BYTES = 20 * 1024 * 1024;

// Every request from the app starts with First Sign's instructions and ends
// with its answer format. Checking both keeps this server from being used as
// a general Gemini relay. It is a deterrent, not a lock: someone who copies
// the app's request could still send photos here, so watch your usage.
const REQUIRED_START = [
  '"system_instruction"',
  "You review photos a homeowner took of the outside of their house for First Sign",
];
const REQUIRED_END = ['"generationConfig"', '"shows_home_exterior"'];
const CHECK_BYTES = 64 * 1024;

// Google's answers for an overloaded or failing model.
const BUSY_STATUSES = new Set([500, 502, 503, 504]);

export default {
  async fetch(request, env) {
    const cors = corsHeaders(env);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: cors });
    }

    const path = new URL(request.url).pathname.replace(/\/+$/, "");
    if (path !== "" && path !== "/review") {
      return error(400, "Send photo checks to /review.", cors);
    }
    if (request.method !== "POST") {
      return error(400, "Only POST is accepted.", cors);
    }
    if (!env.GEMINI_API_KEY) {
      // 401 makes the app's red note point at the key.
      return error(
        401,
        "The review server has no GEMINI_API_KEY secret set.",
        cors,
      );
    }

    const declared = Number(request.headers.get("content-length") || "0");
    if (declared > MAX_BODY_BYTES) {
      return error(413, "Too many or too large photos in one request.", cors);
    }

    // Read the body once as bytes; it is passed on to Gemini as is.
    const body = await request.arrayBuffer();
    if (body.byteLength === 0) {
      return error(400, "The request had no photos.", cors);
    }
    if (body.byteLength > MAX_BODY_BYTES) {
      return error(413, "Too many or too large photos in one request.", cors);
    }
    if (!looksLikeFirstSignCheck(body)) {
      return error(
        400,
        "This server only accepts First Sign photo checks.",
        cors,
      );
    }

    const chosen = (env.GEMINI_MODEL || FALLBACK_MODELS[0]).trim();
    const models = [chosen, ...FALLBACK_MODELS.filter((m) => m !== chosen)];

    let upstream;
    for (const model of models) {
      upstream = await fetch(`${GEMINI_API_BASE}/${model}:generateContent`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          "x-goog-api-key": env.GEMINI_API_KEY,
        },
        body,
      });
      // Missing (404) or busy (5xx): try the next model before giving up.
      if (upstream.status !== 404 && !BUSY_STATUSES.has(upstream.status)) {
        break;
      }
    }

    // Return Gemini's answer (or error) unchanged, so the app can read it.
    const headers = new Headers(cors);
    headers.set(
      "content-type",
      upstream.headers.get("content-type") || "application/json",
    );
    return new Response(upstream.body, { status: upstream.status, headers });
  },
};

function looksLikeFirstSignCheck(body) {
  const bytes = new Uint8Array(body);
  const decoder = new TextDecoder();
  const start = decoder.decode(bytes.subarray(0, CHECK_BYTES));
  const end = decoder.decode(
    bytes.subarray(Math.max(0, bytes.length - CHECK_BYTES)),
  );
  return (
    start.trimStart().startsWith("{") &&
    REQUIRED_START.every((s) => start.includes(s)) &&
    REQUIRED_END.every((s) => end.includes(s))
  );
}

function corsHeaders(env) {
  const allowed = (env.ALLOWED_ORIGIN || "").trim();
  return {
    "access-control-allow-origin": allowed === "" ? "*" : allowed,
    "access-control-allow-methods": "POST, OPTIONS",
    "access-control-allow-headers": "content-type",
    "access-control-max-age": "86400",
  };
}

// Errors use Gemini's own shape so the app shows the message in its red note.
function error(status, message, cors) {
  return new Response(JSON.stringify({ error: { code: status, message } }), {
    status,
    headers: { ...cors, "content-type": "application/json" },
  });
}
