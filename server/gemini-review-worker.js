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
//   4. For the daily limit per visitor: Settings > Bindings > Add > KV
//      namespace, variable name LIMITS, with a namespace made for it. Without
//      it the limit still works, but resets whenever Cloudflare restarts this
//      worker. Open the worker's address in a browser to see which one it is.
//
// Optional settings (Variables and Secrets, type Text):
//   MAX_CHECKS_PER_VISITOR  Photo checks a day from one internet connection.
//                   A scan uses one or two. Default 30.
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
    if (path === "" && request.method === "GET") {
      return new Response(
        JSON.stringify({
          ok: true,
          service: "first-sign-review",
          missing_setup: env.GEMINI_API_KEY ? [] : ["GEMINI_API_KEY"],
          visitor_limit: maxChecks(env),
          visitor_limit_saved: Boolean(env.LIMITS),
        }),
        { status: 200, headers: { ...cors, "content-type": "application/json" } },
      );
    }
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

    const visit = await countVisit(request, env);
    if (!visit.allowed) {
      return error(
        429,
        "You've reached today's limit for photo checks. Please try again tomorrow.",
        cors,
        "VISITOR_LIMIT", // the app looks for this
      );
    }

    const chosen = (env.GEMINI_MODEL || FALLBACK_MODELS[0]).trim();
    const models = [chosen, ...FALLBACK_MODELS.filter((m) => m !== chosen)];

    let upstream;
    try {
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
    } finally {
      // A check that didn't work doesn't use up the visitor's day.
      if (!upstream || !upstream.ok) await visit.giveBack();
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

// Photo checks per visitor and day. KV can take a while to show a new count,
// so this worker also counts in memory. It stops one person, not someone with
// many connections.
const inMemory = new Map();

function maxChecks(env) {
  const n = Number.parseInt(String(env.MAX_CHECKS_PER_VISITOR ?? ""), 10);
  return Number.isFinite(n) && n > 0 ? n : 30;
}

async function countVisit(request, env) {
  const ip = visitorAddress(request);
  if (!ip) return { allowed: true, giveBack: async () => {} };
  const today = new Date().toISOString().slice(0, 10);
  for (const key of inMemory.keys()) {
    if (!key.includes(today)) inMemory.delete(key);
  }
  // Mixed with the secret key, so it can't be turned back into the address.
  const key = `visitor:${today}:${await shortHash(`${env.GEMINI_API_KEY}|${ip}`)}`;
  let stored = 0;
  try {
    if (env.LIMITS) stored = Number((await env.LIMITS.get(key)) || "0");
  } catch (e) {
    console.log("limit not read", String(e));
  }
  // Nothing waits between the check and the count.
  const used = Math.max(stored, inMemory.get(key) || 0);
  if (used >= maxChecks(env)) return { allowed: false };
  inMemory.set(key, used + 1);

  const save = async () => {
    try {
      if (env.LIMITS) {
        await env.LIMITS.put(key, String(inMemory.get(key) || 0), {
          expirationTtl: 2 * 24 * 60 * 60,
        });
      }
    } catch (e) {
      // A homeowner's scan matters more than the count.
      console.log("limit not saved", String(e));
    }
  };
  // Saved before Google answers, so many checks at once are counted too.
  await save();
  return {
    allowed: true,
    async giveBack() {
      inMemory.set(key, Math.max(0, (inMemory.get(key) || 0) - 1));
      await save();
    },
  };
}

/** The visitor's internet address. Homes get a whole IPv6 /64 block. */
function visitorAddress(request) {
  const ip = (request.headers.get("cf-connecting-ip") || "").trim().toLowerCase();
  if (!ip.includes(":")) return ip;
  const [head, tail] = ip.split("::");
  const left = head.split(":");
  const right = tail ? tail.split(":") : [];
  const gap = ip.includes("::")
    ? Array(Math.max(0, 8 - left.length - right.length)).fill("0")
    : [];
  return [...left, ...gap, ...right].slice(0, 4).join(":");
}

async function shortHash(text) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(bytes)]
    .slice(0, 16)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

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
function error(status, message, cors, reason) {
  const body = { error: { code: status, message, status: reason } };
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "content-type": "application/json" },
  });
}

// For server/gemini-review-worker.test.mjs only.
export const testing = { forgetMemory: () => inMemory.clear() };
