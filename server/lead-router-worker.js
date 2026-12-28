// First Sign lead server for Cloudflare Workers.
//
// The app sends each homeowner quote request here. This worker keeps the one
// shared contractor list, picks the best matching contractor by trade and
// service area, and emails them the lead. It also emails you (the owner) a
// copy, and sends the homeowner a short confirmation.
//
// Setup (Cloudflare dashboard + Resend, see docs/LEAD_ROUTER_SETUP.md):
//   1. Create a KV namespace (Storage & Databases > KV), for example
//      "first-sign-leads".
//   2. Create a Worker, paste this whole file over its code, deploy.
//   3. Worker > Settings > Bindings > Add > KV namespace,
//      variable name LEADS, pick the namespace from step 1.
//   4. Worker > Settings > Variables and Secrets:
//        RESEND_API_KEY  (Secret) your Resend API key
//        ADMIN_TOKEN     (Secret) a long random password for the list
//        FROM_EMAIL      (Text)   e.g. First Sign <leads@yourdomain.com>
//                                 (the domain must be verified in Resend)
//        OWNER_EMAIL     (Text)   where your copy of every lead goes
//   5. Upload contractors with scripts/upload_contractors.ps1.
//   6. In the app's formspree.env.json set
//      "LEAD_ROUTER_URL": "https://<your-worker>.workers.dev".
//
// Optional settings (Text):
//   MAX_CONTRACTORS_PER_LEAD  Contractors who get each lead. Default 1
//                             (each lead goes to one contractor only).
//                             Fire leads always go to one, whatever this says.
//   MAX_LEADS_PER_DAY         Leads accepted per day. Default 30, which
//                             keeps a busy day inside Resend's free 100
//                             emails a day (up to 3 emails per lead).
//   MAX_LEADS_PER_VISITOR     Requests a day from one internet connection, and
//                             for one email address. Default 5.
//   HOMEOWNER_CONFIRMATION    "off" to skip the homeowner's email.
//   GOOGLE_PLACES_API_KEY     (Secret) shows a contractor's live Google rating
//                             to the homeowner. Needs googlePlaceId on the
//                             contractor. Leave out to skip it.
//   ALLOWED_ORIGIN            Web address allowed to call this from a
//                             browser. Default: any site.
//
// Endpoints:
//   POST /leads        a quote request from the app (no password)
//   POST /reviews      a homeowner's rating of the contractor who got their
//                      request (needs the review_token from POST /leads)
//   GET, POST /reviews/decide  the page your review email links to, where you
//                      approve or reject the review
//   GET  /contractors  the contractor list   (Authorization: Bearer ADMIN_TOKEN)
//   PUT  /contractors  replace the list      (Authorization: Bearer ADMIN_TOKEN)
//   GET  /             a health check that shows what is set up

const RESEND_API = "https://api.resend.com/emails";
const CONTRACTORS_KEY = "contractors";
const MAX_LEAD_BYTES = 32 * 1024;
const MAX_LIST_BYTES = 512 * 1024;
const MAX_CONTRACTORS = 500;
// Lead records are kept so you can see who got which lead (for billing
// later). They hold no phone number or email address.
const LEAD_RECORD_TTL_SECONDS = 400 * 24 * 60 * 60;

// A contractor averaging under LOW_RATING, once MIN_RATINGS homeowners have
// rated them, is offered a lead only when nobody else matches it.
const LOW_RATING = 3;
const MIN_RATINGS = 3;
// Ratings are looked up for this many of the best matches per lead.
const MAX_RATED_MATCHES = 10;
// Each save emails the owner, so changes to one review are limited.
const MAX_REVIEW_SAVES = 5;

const TRADES = [
  "roofing",
  "siding",
  "gutters",
  "foundation",
  "paint",
  "windows",
  "fascia",
  "restoration",
  "general",
];

// Exclusive fire lead prices in US dollars. A contractor with
// "foundingPilot": true pays the pilot price. Fire leads are never shared.
const FIRE_LEAD_PRICE = 300;
const FIRE_LEAD_PILOT_PRICE = 175;
const FIRE_LEAD_MAX_AGE_DAYS = 30;

export default {
  async fetch(request, env) {
    const cors = corsHeaders(env);
    try {
      if (request.method === "OPTIONS") {
        return new Response(null, { status: 204, headers: cors });
      }
      const path = new URL(request.url).pathname.replace(/\/+$/, "");

      if (path === "" && request.method === "GET") {
        return json(200, health(env), cors);
      }
      if (path === "/leads") {
        if (request.method !== "POST") {
          return error(405, "Send quote requests with POST.", cors);
        }
        return await handleLead(request, env, cors);
      }
      if (path === "/reviews") {
        if (request.method !== "POST") {
          return error(405, "Send reviews with POST.", cors);
        }
        return await handleReview(request, env, cors);
      }
      if (path === "/reviews/decide") {
        return await handleReviewDecision(request, env);
      }
      if (path === "/contractors") {
        return await handleContractors(request, env, cors);
      }
      return error(404, "Unknown address. Use /leads, /reviews or /contractors.", cors);
    } catch (e) {
      console.log("lead server error", e && e.stack ? e.stack : e);
      return error(500, "The lead server hit an error. Please try again.", cors);
    }
  },
};

// ── Leads ──────────────────────────────────────────────────────────────────

async function handleLead(request, env, cors) {
  const missing = missingSetup(env);
  if (missing.length > 0) {
    console.log("lead server not set up, missing:", missing.join(", "));
    return error(503, "The lead server isn't set up yet.", cors);
  }

  const raw = await readLimited(request, MAX_LEAD_BYTES);
  if (raw === null) return error(413, "The request is too large.", cors);

  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return error(400, "The request wasn't valid JSON.", cors);
  }

  const parsed = parseLead(body);
  if (!parsed.ok) return error(400, parsed.message, cors);
  const lead = parsed.lead;

  // A filled honeypot means a bot. Answer as if it worked, send nothing.
  if (lead.honeypot) {
    return json(200, { ok: true, lead_id: lead.id }, cors);
  }

  // A retry of a lead that already went out returns the first result, so
  // the contractor is never emailed twice.
  const leadKey = `lead:${await leadFingerprint(lead)}`;
  const previous = await env.LEADS.get(leadKey, "json");
  if (previous && previous.result) {
    return json(200, { ...previous.result, duplicate: true }, cors);
  }

  const limits = await takeLimits(request, env, lead);
  if (limits.refused) return error(429, limits.refused, cors);

  const contractors = await loadContractors(env);
  const limit = lead.fire ? 1 : positiveInt(env.MAX_CONTRACTORS_PER_LEAD, 1);
  // Nobody gets a lead until their registration and insurance are on file.
  const fits = matchContractors(contractors, lead.trades, lead.address);
  const unchecked = fits.filter((m) => missingChecks(m.contractor).length > 0);
  const turns = await loadTurns(env, lead.fire ? "fire" : "other");
  const { matches, heldBack } = await rankByReviews(
    env,
    turns.order(fits.filter((m) => missingChecks(m.contractor).length === 0)),
  );
  const chosen = matches.filter((m) => isEmail(m.contractor.email)).slice(0, limit);

  const from = env.FROM_EMAIL.trim();
  const sentTo = [];
  for (const m of chosen) {
    const ok = await sendEmail(env, {
      from,
      to: [m.contractor.email.trim()],
      reply_to: isEmail(lead.email) ? lead.email : undefined,
      subject: `New First Sign ${lead.fire ? "FIRE lead" : "lead"} · ${lead.address}`,
      text: contractorEmail(lead, m),
    });
    if (ok) sentTo.push(m);
  }

  const ownerOk = await sendEmail(env, {
    from,
    to: [env.OWNER_EMAIL.trim()],
    reply_to: isEmail(lead.email) ? lead.email : undefined,
    subject:
      (lead.fire ? "FIRE · " : "") +
      (sentTo.length > 0
        ? `Lead sent to ${sentTo.map((m) => displayName(m.contractor)).join(", ")} · ${lead.address}`
        : `Lead with no contractor yet · ${lead.address}`),
    text: ownerEmail(lead, matches, sentTo, heldBack, unchecked),
  });

  if (!ownerOk && sentTo.length === 0) {
    // Nobody has the request, so let the app show its "try again".
    limits.giveBack();
    return error(502, "We couldn't send your request. Please try again.", cors);
  }

  const shown = await Promise.all(
    sentTo.map(async (m) =>
      publicContractor(m.contractor, m.rating || (await loadRating(env, m.contractor.id))),
    ),
  );

  let homeownerOk = false;
  if (isEmail(lead.email) && (env.HOMEOWNER_CONFIRMATION || "").trim() !== "off") {
    homeownerOk = await sendEmail(env, {
      from,
      to: [lead.email],
      reply_to: env.OWNER_EMAIL.trim(),
      subject: "We received your First Sign quote request",
      text: homeownerEmail(lead, sentTo.length, shown, sentTo),
    });
  }

  const result = {
    ok: true,
    lead_id: lead.id,
    contractors_matched: matches.length,
    contractors_notified: sentTo.length,
    owner_notified: ownerOk,
    homeowner_confirmed: homeownerOk,
    contractors: shown,
  };
  if (sentTo.length > 0) {
    // Lets this homeowner, and nobody else, rate who got their request.
    const token = crypto.randomUUID();
    try {
      await env.LEADS.put(
        `review-token:${token}`,
        JSON.stringify({
          lead_id: lead.id,
          home: await shortHash(tokens(lead.address).join(" ")),
          contractors: shown.map(({ id, name }) => ({ id, name })),
          saves: 0,
        }),
        { expirationTtl: LEAD_RECORD_TTL_SECONDS },
      );
      result.review_token = token;
    } catch (e) {
      console.log("review token not saved", String(e));
    }
  }

  await limits.save();
  if (sentTo.length > 0) await turns.save(sentTo, contractors);
  if (limits.lastOfDay) {
    await sendEmail(env, {
      from,
      to: [env.OWNER_EMAIL.trim()],
      subject: "First Sign reached its request limit for today",
      text:
        "That was the last quote request First Sign takes today. Homeowners " +
        "are asked to try again tomorrow.\n\nIf the requests are real, raise " +
        "MAX_LEADS_PER_DAY on the lead server. Each one can send 3 emails, so " +
        "check your Resend plan first.",
    });
  }
  await putQuietly(
    env,
    leadKey,
    JSON.stringify({
      received_at: new Date().toISOString(),
      lead_id: lead.id,
      address: lead.address,
      trades: lead.trades,
      score: lead.score,
      sent_to: sentTo.map((m) => m.contractor.id),
      ...(lead.fire && {
        lead_type: "fire",
        fire_date: lead.fire.date,
        price_usd: sentTo.length > 0 ? fireLeadPrice(sentTo[0].contractor) : null,
      }),
      result,
    }),
    { expirationTtl: LEAD_RECORD_TTL_SECONDS },
  );

  // Google doesn't allow its ratings to be kept, so they are fetched now, for
  // this answer only, and never stored.
  const google = await Promise.all(
    sentTo.map((m) => googleRating(env, m.contractor.googlePlaceId)),
  );
  return json(
    200,
    {
      ...result,
      contractors: shown.map((c, i) => (google[i] ? { ...c, google: google[i] } : c)),
    },
    cors,
  );
}

// ── Turns ──────────────────────────────────────────────────────────────────

const turnsInMemory = new Map();

/**
 * Who got a lead when, as { contractor id: number }, higher is later. Fire
 * leads are counted apart, so a small job never costs someone a fire lead.
 */
async function loadTurns(env, kind) {
  const key = `turns:${kind}`;
  let last = {};
  try {
    last = (await env.LEADS.get(key, "json")) || {};
  } catch (e) {
    console.log("turns unavailable", String(e));
  }
  // KV can take a while to show the latest lead; this worker remembers it.
  for (const [id, n] of Object.entries(turnsInMemory.get(key) || {})) {
    last[id] = Math.max(last[id] || 0, n);
  }
  return {
    /** Among equally good matches, whoever waited longest goes first. */
    order: (matches) =>
      [...matches].sort(
        (a, b) =>
          b.score - a.score ||
          (last[a.contractor.id] || 0) - (last[b.contractor.id] || 0),
      ),
    async save(sentTo, contractors) {
      const next = Math.max(0, ...Object.values(last)) + 1;
      for (const m of sentTo) last[m.contractor.id] = next;
      const listed = new Set(contractors.map((c) => c.id));
      const kept = Object.fromEntries(
        Object.entries(last).filter(([id]) => listed.has(id)),
      );
      turnsInMemory.set(key, kept);
      await putQuietly(env, key, JSON.stringify(kept));
    },
  };
}

// ── Limits ─────────────────────────────────────────────────────────────────

// KV can take a while to show a new count, so this worker also counts in
// memory. That catches most bursts; it isn't a hard lock.
const inMemory = new Map();

/**
 * Counts this request against the daily limits: everyone together, one
 * internet connection, and one email address.
 */
async function takeLimits(request, env, lead) {
  const today = new Date().toISOString().slice(0, 10);
  for (const key of inMemory.keys()) {
    if (!key.includes(today)) inMemory.delete(key);
  }
  const perVisitor = positiveInt(env.MAX_LEADS_PER_VISITOR, 5);
  const perDay = positiveInt(env.MAX_LEADS_PER_DAY, 30);
  const tooMany = "You've sent several requests today. Please try again tomorrow.";
  const limits = [
    {
      key: `count:${today}`,
      max: perDay,
      message: "We've had a lot of requests today. Please try again tomorrow.",
    },
  ];
  const ip = visitorAddress(request);
  if (ip) {
    // Mixed with a secret, so the stored key can't be turned back into the
    // address.
    const id = await shortHash(`${env.RESEND_API_KEY}|${ip}`);
    limits.push({ key: `visitor:${today}:${id}`, max: perVisitor, message: tooMany });
  }
  if (lead.email) {
    const id = await shortHash(`${env.RESEND_API_KEY}|${lead.email.toLowerCase()}`);
    limits.push({ key: `email:${today}:${id}`, max: perVisitor, message: tooMany });
  }
  const stored = await Promise.all(limits.map((l) => env.LEADS.get(l.key)));
  // Nothing waits between the check and the count below.
  limits.forEach((l, i) => {
    l.used = Math.max(Number(stored[i] || "0"), inMemory.get(l.key) || 0);
  });
  const full = limits.find((l) => l.used >= l.max);
  if (full) return { refused: full.message };
  for (const l of limits) inMemory.set(l.key, l.used + 1);
  return {
    lastOfDay: limits[0].used + 1 === perDay,
    giveBack() {
      for (const l of limits) inMemory.set(l.key, inMemory.get(l.key) - 1);
    },
    async save() {
      for (const l of limits) {
        await putQuietly(env, l.key, String(l.used + 1), {
          expirationTtl: 2 * 24 * 60 * 60,
        });
      }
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
  const gap = ip.includes("::") ? Array(Math.max(0, 8 - left.length - right.length)).fill("0") : [];
  return [...left, ...gap, ...right].slice(0, 4).join(":");
}

/** Saves a record. The emails already went out, so a failure is only logged. */
async function putQuietly(env, key, value, options) {
  try {
    await env.LEADS.put(key, value, options);
  } catch (e) {
    console.log("not saved", key.split(":")[0], String(e));
  }
}

// ── Reviews ────────────────────────────────────────────────────────────────

/** Saves a homeowner's rating of a contractor who got their request. */
async function handleReview(request, env, cors) {
  if (missingSetup(env).length > 0) {
    return error(503, "The lead server isn't set up yet.", cors);
  }
  const raw = await readLimited(request, MAX_LEAD_BYTES);
  if (raw === null) return error(413, "The review is too long.", cors);
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return error(400, "The request wasn't valid JSON.", cors);
  }
  if (!body || typeof body !== "object") {
    return error(400, "The request wasn't a review.", cors);
  }

  const token = String(body.review_token || "");
  const known = /^[0-9a-f-]{36}$/.test(token)
    ? await env.LEADS.get(`review-token:${token}`, "json")
    : null;
  const contractor =
    known && known.contractors.find((c) => c.id === String(body.contractor_id || ""));
  if (!contractor) {
    return error(403, "You can only rate a contractor who got your request.", cors);
  }
  const stars = body.stars;
  if (!Number.isInteger(stars) || stars < 1 || stars > 5) {
    return error(400, "Please pick 1 to 5 stars.", cors);
  }
  if (body.job_done !== true) {
    return error(400, "Please rate them after they've done the work.", cors);
  }
  if (known.saves >= MAX_REVIEW_SAVES) {
    return error(429, "This review can't be changed any more.", cors);
  }
  const comment = String(body.comment || "").trim().slice(0, 1000);

  // It counts only once the owner approves it. One review per property and
  // contractor: an approved one replaces the one before.
  const key = `${await reviewPrefix(contractor.id)}${known.home}`;
  const before = await env.LEADS.get(key, "json");
  const id = crypto.randomUUID();
  await env.LEADS.put(
    `review-pending:${id}`,
    JSON.stringify({
      key,
      contractor_name: contractor.name,
      review: {
        contractor_id: contractor.id,
        lead_id: known.lead_id,
        stars,
        comment,
        at: new Date().toISOString(),
      },
    }),
    { expirationTtl: LEAD_RECORD_TTL_SECONDS },
  );
  const told = await sendEmail(env, {
    from: env.FROM_EMAIL.trim(),
    to: [env.OWNER_EMAIL.trim()],
    subject: `Approve review: ${stars} of 5 for ${contractor.name}`,
    text: [
      `A homeowner rated ${contractor.name} ${stars} of 5.`,
      "It doesn't count until you approve it here:",
      `${new URL(request.url).origin}/reviews/decide?id=${id}`,
      "",
      "COMMENT (only you see this)",
      comment || "(none)",
      "",
      `Lead id: ${known.lead_id}`,
      "Search your inbox for that id to find the homeowner's request.",
      ...(before
        ? [`This would replace the ${before.stars} of 5 already counted for this property.`]
        : []),
      "",
      REVIEW_RULE,
    ].join("\n"),
  });
  if (!told) {
    // Without the email nobody could approve it.
    await env.LEADS.delete(`review-pending:${id}`);
    return error(502, "We couldn't send your review. Please try again.", cors);
  }
  await env.LEADS.put(
    `review-token:${token}`,
    JSON.stringify({ ...known, saves: known.saves + 1 }),
    { expirationTtl: LEAD_RECORD_TTL_SECONDS },
  );
  return json(200, { ok: true }, cors);
}

const REVIEW_RULE =
  "Reject a review only if it's fake or not about a real job, never because " +
  "the rating is low.";

/**
 * The page behind the link in the review email. Opening it changes nothing,
 * because mail apps open links by themselves; the buttons do. The id in the
 * link is the password.
 */
async function handleReviewDecision(request, env) {
  if (missingSetup(env).length > 0) {
    return page(503, "Not set up yet", "<p>The lead server isn't set up yet.</p>");
  }
  const id = new URL(request.url).searchParams.get("id") || "";
  const pendingKey = `review-pending:${id}`;
  const pending = /^[0-9a-f-]{36}$/.test(id)
    ? await env.LEADS.get(pendingKey, "json")
    : null;
  if (!pending) {
    return page(
      404,
      "Nothing to approve",
      "<p>This review was already approved or rejected, or the link is incomplete.</p>",
    );
  }
  const { review } = pending;
  const name = escapeHtml(pending.contractor_name);

  if (request.method === "GET") {
    return page(
      200,
      "Approve this review?",
      `<p><b>${review.stars} of 5</b> for <b>${name}</b></p>
<p class="comment">${escapeHtml(review.comment || "(no comment)")}</p>
<p>Lead id: ${escapeHtml(review.lead_id)}</p>
<p>${REVIEW_RULE}</p>
<form method="post">
<button name="decision" value="approve">Approve</button>
<button name="decision" value="reject" class="plain">Reject as fake</button>
</form>`,
    );
  }
  if (request.method !== "POST") {
    return page(405, "Not possible", "<p>Open the link from the email.</p>");
  }

  const form = new URLSearchParams((await readLimited(request, 1024)) || "");
  const decision = form.get("decision");
  if (decision === "reject") {
    await env.LEADS.delete(pendingKey);
    return page(200, "Rejected", `<p>The review for ${name} won't count.</p>`);
  }
  if (decision !== "approve") {
    return page(400, "Please choose", "<p>Go back and press Approve or Reject.</p>");
  }
  const current = await env.LEADS.get(pending.key, "json");
  if (current && current.at > review.at) {
    await env.LEADS.delete(pendingKey);
    return page(
      200,
      "Already replaced",
      "<p>You approved a newer review from the same property, so that one stays.</p>",
    );
  }
  await env.LEADS.put(pending.key, JSON.stringify(review), {
    metadata: { stars: review.stars },
  });
  await env.LEADS.delete(pendingKey);
  return page(
    200,
    "Approved",
    `<p>${review.stars} of 5 now counts for ${name}. It can take a minute to show.</p>`,
  );
}

function escapeHtml(text) {
  return String(text ?? "").replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);
}

function page(status, title, body) {
  return new Response(
    `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${title} · First Sign</title>
<style>
body{font:17px/1.5 system-ui,sans-serif;max-width:32rem;margin:2rem auto;padding:0 1rem;color:#1c1917}
.comment{white-space:pre-wrap;overflow-wrap:anywhere;padding:1rem;background:#f5f5f4;border-radius:8px}
button{font:inherit;padding:.7rem 1.2rem;margin:0 .5rem .5rem 0;border:1px solid #0f766e;border-radius:8px;background:#0f766e;color:#fff}
.plain{background:#fff;color:#1c1917;border-color:#78716c}
</style></head><body><h1>${title}</h1>${body}</body></html>`,
    {
      status,
      headers: {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
        "content-security-policy":
          "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; " +
          "base-uri 'none'; frame-ancestors 'none'",
        "referrer-policy": "no-referrer",
        "x-robots-tag": "noindex",
      },
    },
  );
}

async function reviewPrefix(contractorId) {
  return `review:${await shortHash(contractorId)}:`;
}

/** A contractor's approved First Sign reviews: { average, count }. */
async function loadRating(env, contractorId) {
  let found;
  try {
    found = await env.LEADS.list({ prefix: await reviewPrefix(contractorId) });
  } catch (e) {
    // A quote request matters more than its rating.
    console.log("ratings unavailable", String(e));
    return { average: null, count: 0 };
  }
  const stars = found.keys
    .map((k) => k.metadata && k.metadata.stars)
    .filter((n) => Number.isInteger(n));
  if (stars.length === 0) return { average: null, count: 0 };
  return {
    average: stars.reduce((sum, n) => sum + n, 0) / stars.length,
    count: stars.length,
  };
}

/** Moves contractors with low reviews behind every other match. */
async function rankByReviews(env, matches) {
  const top = await Promise.all(
    matches.slice(0, MAX_RATED_MATCHES).map(async (m) => ({
      ...m,
      rating: await loadRating(env, m.contractor.id),
    })),
  );
  const low = (m) =>
    m.rating.count >= MIN_RATINGS && m.rating.average < LOW_RATING;
  const heldBack = top.filter(low);
  return {
    matches: [
      ...top.filter((m) => !low(m)),
      ...matches.slice(MAX_RATED_MATCHES),
      ...heldBack,
    ],
    heldBack,
  };
}

/** What a contractor still needs on file before getting any lead. */
function missingChecks(c, today = new Date().toISOString().slice(0, 10)) {
  const missing = [];
  if (!c.registrationNumber || !c.registrationCheckedOn) {
    missing.push("checked registration");
  }
  if (!c.insuranceValidUntil || c.insuranceValidUntil < today) {
    missing.push("current insurance");
  }
  return missing;
}

/** What a homeowner may see about a contractor. No email or phone. */
function publicContractor(c, rating, today = new Date().toISOString().slice(0, 10)) {
  const out = {
    id: c.id,
    name: displayName(c),
    review_count: rating.count,
  };
  if (rating.count > 0) out.rating = Math.round(rating.average * 10) / 10;
  // Shown only when the owner recorded the day they looked it up.
  if (c.registrationNumber && c.registrationCheckedOn) {
    out.registration = c.registrationNumber;
    out.registration_checked_on = c.registrationCheckedOn;
  }
  if (c.insuranceValidUntil && c.insuranceValidUntil >= today) {
    out.insurance_valid_until = c.insuranceValidUntil;
  }
  return out;
}

/** Live Google rating, or null when it's not set up or doesn't answer. */
async function googleRating(env, placeId) {
  const key = (env.GOOGLE_PLACES_API_KEY || "").trim();
  if (key === "" || !placeId) return null;
  try {
    const res = await fetch(`https://places.googleapis.com/v1/places/${placeId}`, {
      headers: {
        "x-goog-api-key": key,
        "x-goog-fieldmask": "rating,userRatingCount",
      },
      signal: AbortSignal.timeout(4000),
    });
    if (!res.ok) {
      console.log("google rating failed", res.status);
      return null;
    }
    const place = await res.json();
    return typeof place.rating === "number" && place.userRatingCount > 0
      ? { rating: place.rating, review_count: place.userRatingCount }
      : null;
  } catch (e) {
    console.log("google rating failed", String(e));
    return null;
  }
}

/** Checks and trims a quote request from the app. */
function parseLead(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return { ok: false, message: "The request wasn't a quote request." };
  }
  const str = (key, max) => {
    const v = body[key];
    if (v === undefined || v === null) return "";
    return String(v).trim().slice(0, max);
  };
  // These go into email subjects, which can't hold a line break.
  const line = (key, max) =>
    str(key, max).replace(/\s*,?\s*[\r\n]+\s*/g, ", ").replace(/\s+/g, " ");
  const lead = {
    id: str("lead_id", 100),
    name: line("name", 120),
    phone: line("phone", 40),
    email: str("email", 200),
    address: line("property_address", 300),
    preferredContact: str("preferred_contact", 80),
    notes: str("homeowner_notes", 2000),
    score: Number.isFinite(Number(body.report_score))
      ? Math.round(Number(body.report_score))
      : null,
    condition: str("condition_label", 120),
    findings: str("top_findings", 3000),
    planningRange: str("planning_range", 200),
    planningNote: str("planning_range_note", 400),
    findingsCount: Number.isFinite(Number(body.findings_count))
      ? Math.round(Number(body.findings_count))
      : 0,
    photoCount: Number.isFinite(Number(body.photo_count))
      ? Math.round(Number(body.photo_count))
      : 0,
    trades: Array.isArray(body.trades)
      ? [...new Set(body.trades.map((t) => normalizeTrade(String(t))))].filter(
          (t) => TRADES.includes(t),
        )
      : [],
    honeypot: str("_gotcha", 200) !== "",
    fire: null,
  };
  if (str("lead_type", 20) === "fire") {
    lead.fire = {
      date: str("fire_date", 10),
      claimOpen: str("insurance_claim_open", 20),
      adjusterAssigned: str("adjuster_assigned", 20),
      occupied: str("occupied", 20),
    };
    lead.fire.confirmed =
      body.owner_confirmed === true && body.call_confirmed === true;
    // Fire goes to restoration contractors, whatever else the report found.
    lead.trades = ["restoration"];
  }

  if (lead.id === "") return { ok: false, message: "The request had no id." };
  if (lead.name === "") return { ok: false, message: "Please add your name." };
  if (lead.address === "") {
    return { ok: false, message: "Please add the property address." };
  }
  if (lead.email !== "" && !isEmail(lead.email)) {
    return { ok: false, message: "That email address doesn't look right." };
  }
  if (lead.phone === "" && lead.email === "") {
    return { ok: false, message: "Please add a phone number or email." };
  }
  if (lead.fire && !lead.fire.confirmed) {
    return {
      ok: false,
      message:
        "Please confirm that you own the house and agree to a contractor call.",
    };
  }
  return { ok: true, lead };
}

function leadFingerprint(lead) {
  return shortHash(
    [lead.id, lead.email.toLowerCase(), lead.phone, lead.address].join("|"),
  );
}

async function shortHash(text) {
  const data = new TextEncoder().encode(text);
  const hash = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(hash)]
    .slice(0, 16)
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

// ── Contractor list ────────────────────────────────────────────────────────

async function handleContractors(request, env, cors) {
  const admin = (env.ADMIN_TOKEN || "").trim();
  if (admin === "") {
    return error(401, "The lead server has no ADMIN_TOKEN secret set.", cors);
  }
  const auth = request.headers.get("authorization") || "";
  const given = auth.replace(/^Bearer\s+/i, "").trim();
  if (!sameText(given, admin)) {
    return error(401, "Wrong or missing admin password.", cors);
  }
  if (!env.LEADS) {
    return error(503, "The lead server has no LEADS KV binding.", cors);
  }

  if (request.method === "GET") {
    return json(200, { contractors: await loadContractors(env) }, cors);
  }
  if (request.method !== "PUT") {
    return error(405, "Use GET to read the list or PUT to replace it.", cors);
  }

  const raw = await readLimited(request, MAX_LIST_BYTES);
  if (raw === null) return error(413, "The contractor list is too large.", cors);
  let body;
  try {
    body = JSON.parse(raw);
  } catch {
    return error(400, "The contractor list wasn't valid JSON.", cors);
  }
  const list = Array.isArray(body) ? body : body && body.contractors;
  const parsed = parseContractors(list);
  if (!parsed.ok) return error(400, parsed.message, cors);

  await env.LEADS.put(CONTRACTORS_KEY, JSON.stringify(parsed.contractors));
  return json(
    200,
    {
      ok: true,
      saved: parsed.contractors.length,
      active: parsed.contractors.filter((c) => c.isActive).length,
      area_warnings: parsed.contractors.flatMap((c) =>
        c.serviceAreas
          .filter((a) => areaProblem(a) !== null)
          .map((a) => `${displayName(c)}: "${a}" won't match: ${areaProblem(a)}`),
      ),
      no_leads_yet: parsed.contractors
        .filter((c) => c.isActive && missingChecks(c).length > 0)
        .map((c) => `${displayName(c)}: no ${missingChecks(c).join(" or ")} on file`),
    },
    cors,
  );
}

/**
 * Checks a contractor list. Uses the app's own contractor format
 * (id, name, companyName, trades, serviceAreas, phone, email, isActive).
 */
function parseContractors(list) {
  if (!Array.isArray(list)) {
    return { ok: false, message: "Send a list of contractors." };
  }
  if (list.length > MAX_CONTRACTORS) {
    return { ok: false, message: `Send at most ${MAX_CONTRACTORS} contractors.` };
  }
  const out = [];
  const ids = new Set();
  for (let i = 0; i < list.length; i++) {
    const c = list[i];
    const n = i + 1;
    if (!c || typeof c !== "object") {
      return { ok: false, message: `Contractor ${n} isn't an object.` };
    }
    const name = String(c.name || "").trim().slice(0, 120);
    const companyName = String(c.companyName || c.company_name || "")
      .trim()
      .slice(0, 120);
    const email = String(c.email || "").trim().slice(0, 200);
    const label = companyName || name || `Contractor ${n}`;
    if (name === "" && companyName === "") {
      return { ok: false, message: `Contractor ${n} needs a name.` };
    }
    if (!isEmail(email)) {
      return { ok: false, message: `${label} needs a valid email address.` };
    }
    const rawTrades = Array.isArray(c.trades) ? c.trades : [];
    const trades = [...new Set(rawTrades.map((t) => normalizeTrade(String(t))))]
      .filter((t) => t !== "");
    if (trades.length === 0) {
      return { ok: false, message: `${label} needs at least one trade.` };
    }
    const rawAreas = Array.isArray(c.serviceAreas)
      ? c.serviceAreas
      : Array.isArray(c.service_areas)
        ? c.service_areas
        : [];
    const serviceAreas = rawAreas
      .map((a) => String(a).trim().slice(0, 100))
      .filter((a) => a !== "");
    let id = String(c.id || "").trim().slice(0, 100);
    if (id === "") id = `contractor_${n}`;
    if (ids.has(id)) {
      return { ok: false, message: `Two contractors share the id ${id}.` };
    }
    ids.add(id);

    const checks = {};
    const registrationNumber = String(c.registrationNumber || "").trim().slice(0, 40);
    if (registrationNumber !== "") checks.registrationNumber = registrationNumber;
    for (const field of ["registrationCheckedOn", "insuranceValidUntil"]) {
      const day = String(c[field] || "").trim();
      if (day === "") continue;
      if (!isDay(day)) {
        return {
          ok: false,
          message: `${label}: write ${field} as a date like 2027-01-31.`,
        };
      }
      checks[field] = day;
    }
    const placeId = String(c.googlePlaceId || "").trim();
    if (placeId !== "") {
      if (!/^[A-Za-z0-9_-]{10,300}$/.test(placeId)) {
        return { ok: false, message: `${label}: googlePlaceId doesn't look right.` };
      }
      checks.googlePlaceId = placeId;
    }
    out.push({
      id,
      name,
      companyName,
      trades,
      serviceAreas,
      phone: String(c.phone || "").trim().slice(0, 40),
      email,
      isActive: c.isActive !== false && c.active !== false,
      ...(c.foundingPilot === true && { foundingPilot: true }),
      ...checks,
    });
  }
  return { ok: true, contractors: out };
}

async function loadContractors(env) {
  const list = await env.LEADS.get(CONTRACTORS_KEY, "json");
  return Array.isArray(list) ? list : [];
}

// ── Matching ───────────────────────────────────────────────────────────────
// Trades and ranking follow lib/services/contractor_matching.dart. Service
// areas are read more fully here: states, NJ counties, and not street names.

/** Same as ContractorTrade.normalize in the app. */
function normalizeTrade(raw) {
  const t = raw.trim().toLowerCase();
  if (t === "") return t;
  if (
    t === "restoration" ||
    /\bfire\b|(?:water|damage|disaster) restoration|restoration contractor|water damage/.test(t)
  ) {
    return "restoration";
  }
  if (t === "roofing" || t.includes("roof") || t.includes("shingle")) {
    return "roofing";
  }
  if (t.includes("siding") || t.includes("cladding")) return "siding";
  if (t.includes("gutter") || t.includes("downspout") || t.includes("eave")) {
    return "gutters";
  }
  if (
    t.includes("foundation") ||
    t.includes("masonry") ||
    t.includes("structural")
  ) {
    return "foundation";
  }
  if (t.includes("paint") || t.includes("coating")) return "paint";
  if (t.includes("window") || t.includes("glazing") || t.includes("seal")) {
    return "windows";
  }
  if (t.includes("fascia") || t.includes("soffit") || t.includes("trim")) {
    return "fascia";
  }
  if (
    t.includes("general") ||
    t.includes("handyman") ||
    t.includes("exterior")
  ) {
    return "general";
  }
  return t;
}

/**
 * Ranks active contractors whose trades and service area fit the lead.
 * Best match first. No trades means no match (nothing is blasted out).
 */
function matchContractors(contractors, trades, address) {
  const needed = new Set(trades);
  if (needed.size === 0) return [];
  const matches = [];
  for (const c of contractors) {
    if (!c || c.isActive === false) continue;
    const have = new Set((c.trades || []).map(normalizeTrade));
    let hit = [...have].filter((t) => needed.has(t));
    // A fire job needs a restoration contractor, not a generalist.
    if (hit.length === 0 && have.has("general") && !needed.has("restoration")) {
      hit = ["general"];
    }
    if (hit.length === 0) continue;

    const areas = (c.serviceAreas || []).filter((a) => String(a).trim() !== "");
    const open = areas.length === 0;
    let specific = false;
    if (!open) {
      specific = serviceAreaOverlapsAddress(areas, address);
      if (!specific) continue;
    }

    let score = 0;
    for (const t of hit) score += t === "general" ? 1 : 12;
    score += specific ? 20 : 5;
    matches.push({
      contractor: c,
      score,
      matchedTrades: hit,
      areaSpecificMatch: specific,
    });
  }
  matches.sort((a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    if (a.areaSpecificMatch !== b.areaSpecificMatch) {
      return a.areaSpecificMatch ? -1 : 1;
    }
    return displayName(a.contractor)
      .toLowerCase()
      .localeCompare(displayName(b.contractor).toLowerCase());
  });
  return matches;
}

function tokens(text) {
  return text
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, " ")
    .split(/\s+/)
    .filter((t) => t !== "");
}

// ── Places ─────────────────────────────────────────────────────────────────

/** State code: [name, the first three digits of its ZIP codes]. */
const STATES = {
  AK: ["alaska", "995-999"],
  AL: ["alabama", "350-369"],
  AR: ["arkansas", "716-729"],
  AZ: ["arizona", "850-865"],
  CA: ["california", "900-961"],
  CO: ["colorado", "800-816"],
  CT: ["connecticut", "060-069"],
  DC: ["district of columbia", "200 202-205"],
  DE: ["delaware", "197-199"],
  FL: ["florida", "320-339 341-349"],
  GA: ["georgia", "300-319 398-399"],
  HI: ["hawaii", "967-968"],
  IA: ["iowa", "500-528"],
  ID: ["idaho", "832-838"],
  IL: ["illinois", "600-629"],
  IN: ["indiana", "460-479"],
  KS: ["kansas", "660-679"],
  KY: ["kentucky", "400-427"],
  LA: ["louisiana", "700-714"],
  MA: ["massachusetts", "010-027 055"],
  MD: ["maryland", "206-212 214-219"],
  ME: ["maine", "039-049"],
  MI: ["michigan", "480-499"],
  MN: ["minnesota", "550-567"],
  MO: ["missouri", "630-658"],
  MS: ["mississippi", "386-397"],
  MT: ["montana", "590-599"],
  NC: ["north carolina", "270-289"],
  ND: ["north dakota", "580-588"],
  NE: ["nebraska", "680-693"],
  NH: ["new hampshire", "030-038"],
  NJ: ["new jersey", "070-089"],
  NM: ["new mexico", "870-884"],
  NV: ["nevada", "889-898"],
  NY: ["new york", "005 100-149"],
  OH: ["ohio", "430-459"],
  OK: ["oklahoma", "730-732 734-749"],
  OR: ["oregon", "970-979"],
  PA: ["pennsylvania", "150-196"],
  RI: ["rhode island", "028-029"],
  SC: ["south carolina", "290-299"],
  SD: ["south dakota", "570-577"],
  TN: ["tennessee", "370-385"],
  TX: ["texas", "733 750-799 885"],
  UT: ["utah", "840-847"],
  VA: ["virginia", "201 220-246"],
  VT: ["vermont", "050-054 056-059"],
  WA: ["washington", "980-994"],
  WI: ["wisconsin", "530-549"],
  WV: ["west virginia", "247-268"],
  WY: ["wyoming", "820-831"],
};

/** ZIP codes by New Jersey county, from the public `zipcodes` data set. */
const NJ_COUNTIES = {
  "atlantic":
    "08037 08201 08203 08205 08213 08215 08217 08220-08221 08225 " +
    "08231-08232 08234 08240-08241 08244 08310 08317 08319 08326 08330 " +
    "08340-08342 08346 08350 08401-08406",
  "bergen":
    "07010 07020 07022 07024 07026 07031 07057 07070-07075 07401 07407 " +
    "07410 07417 07423 07430 07432 07436 07446 07450-07452 07458 07463 " +
    "07481 07495 07601-07608 07620-07621 07624 07626-07628 07630-07632 " +
    "07640-07650 07652-07653 07656-07657 07660-07663 07666 07670 " +
    "07675-07677 07699",
  "burlington":
    "08010-08011 08015-08016 08019 08022 08036 08041-08042 08046 08048 " +
    "08052-08055 08057 08060 08064-08065 08068 08073 08075-08077 08088 " +
    "08224 08505 08511 08515 08518 08554 08562 08640-08641",
  "camden":
    "08002-08004 08007 08009 08012 08018 08021 08026 08029-08031 " +
    "08033-08035 08043 08045 08049 08059 08078 08081 08083-08084 08089 " +
    "08091 08095 08099 08101-08110",
  "cape may":
    "08202 08204 08210 08212 08214 08218-08219 08223 08226 08230 " +
    "08242-08243 08245-08248 08250-08252 08260 08270",
  "cumberland":
    "08302 08311 08313-08316 08320-08321 08323-08324 08327 08329 08332 " +
    "08345 08348-08349 08352-08353 08360-08362",
  "essex":
    "07003-07004 07006-07007 07009 07017-07019 07021 07028 07039-07044 " +
    "07050-07052 07068 07078-07079 07101-07112 07114 07175 07182 07184 " +
    "07188-07189 07191-07195 07198-07199",
  "gloucester":
    "08014 08020 08025 08027-08028 08032 08039 08051 08056 08061-08063 " +
    "08066 08071 08074 08080 08085-08086 08090 08093-08094 08096-08097 " +
    "08312 08322 08328 08343-08344",
  "hudson":
    "07002 07029-07030 07032 07047 07086-07087 07093-07094 07096-07097 " +
    "07099 07302-07311 07395 07399",
  "hunterdon":
    "07830 07979 08530 08551 08556-08557 08559 08801-08804 08809 08822 " +
    "08825-08827 08829 08833-08834 08848 08858 08867-08868 08870 08885 " +
    "08887-08889",
  "mercer":
    "08512 08520 08525 08534 08540-08544 08550 08560-08561 08601-08611 " +
    "08618-08620 08625 08628-08629 08638 08645-08648 08650 08666 " +
    "08690-08691 08695",
  "middlesex":
    "07001 07008 07064 07067 07077 07080 07095 08536 08810 08812 " +
    "08816-08818 08820 08824 08828 08830-08832 08837 08840 08846 08850 " +
    "08852 08854-08855 08857 08859 08861-08863 08871-08872 08879 08882 " +
    "08884 08899 08901-08906 08922 08933 08988-08989",
  "monmouth":
    "07701-07704 07709-07712 07715-07724 07726-07728 07730-07735 " +
    "07737-07740 07746-07748 07750-07758 07760 07762-07765 07799 08501 " +
    "08510 08514 08526 08535 08555 08720 08730 08736 08750",
  "morris":
    "07005 07034-07035 07045-07046 07054 07058 07082 07405 07438 07440 " +
    "07444 07457 07801-07803 07806 07828 07834 07836 07842 07845 07847 " +
    "07849-07850 07852-07853 07856-07857 07866 07869-07870 07876 07878 " +
    "07885 07926-07928 07930 07932-07933 07935-07936 07940 07945-07946 " +
    "07950 07960-07963 07970 07976 07980-07981 07983 07999",
  "ocean":
    "08005-08006 08008 08050 08087 08092 08527 08533 08701 08721-08724 " +
    "08731-08735 08738-08742 08751-08759",
  "passaic":
    "07011-07015 07055 07403 07420-07421 07424 07435 07442 07456 07465 " +
    "07470 07474 07477 07480 07501-07514 07522 07524 07533 07538 " +
    "07543-07544",
  "salem":
    "08001 08023 08038 08067 08069-08070 08072 08079 08098 08318 08347",
  "somerset":
    "07059 07069 07920-07921 07924 07931 07934 07938-07939 07977-07978 " +
    "08502 08504 08528 08553 08558 08805 08807 08821 08823 08835-08836 " +
    "08844 08853 08869 08873 08875-08876 08880 08890",
  "sussex":
    "07416 07418-07419 07422 07428 07439 07460-07462 07821-07822 " +
    "07826-07827 07837 07839 07843 07848 07851 07855 07860 07871 " +
    "07874-07875 07877 07879 07881 07890",
  "union":
    "07016 07023 07027 07033 07036 07060-07063 07065-07066 07076 07081 " +
    "07083 07088 07090-07092 07201-07208 07901-07902 07922 07974",
  "warren":
    "07820 07823 07825 07829 07831-07833 07838 07840 07844 07846 07863 " +
    "07865 07880 07882 08808 08865 08886",
};

const STREET_WORDS = new Set(
  ("st street ave avenue av rd road dr drive ln lane blvd boulevard ct court " +
    "pl place ter terrace way pkwy parkway hwy highway cir circle sq square " +
    "tpke turnpike pike trl trail").split(" "),
);

/** True when [number] is in a list like "07001 07003-07004". */
function inRanges(number, ranges) {
  return ranges.split(" ").some((r) => {
    const [from, to = from] = r.split("-");
    return number >= from && number <= to;
  });
}

function stateOfZip(zip) {
  const found = Object.entries(STATES).find(([, [, zips]]) =>
    inRanges(zip.slice(0, 3), zips),
  );
  return found ? found[0] : null;
}

/** Splits a state off the end: "union new jersey" is ["union"] and NJ. */
function splitState(words) {
  const text = words.join(" ");
  // Longest names first, so "west virginia" isn't read as "virginia".
  const byName = Object.entries(STATES).sort((a, b) => b[1][0].length - a[1][0].length);
  for (const [code, [name]] of byName) {
    if (text === name || text.endsWith(` ${name}`)) {
      return { words: words.slice(0, words.length - name.split(" ").length), state: code };
    }
  }
  const last = (words[words.length - 1] || "").toUpperCase();
  return STATES[last]
    ? { words: words.slice(0, -1), state: last }
    : { words, state: null };
}

/** The ZIP, state and town words of an address, without its street name. */
function readAddress(address) {
  const all = tokens(address);
  // A five-digit first word is a house number.
  const zip = all.filter((t, i) => i > 0 && /^\d{5}$/.test(t)).pop() || null;
  const words = [];
  for (const part of String(address).split(/[,\n]/)) {
    let t = tokens(part).filter((w) => w !== zip);
    if (/^\d/.test(t[0] || "")) {
      // "12 Clifton Ave Newark" is in Newark, not in Clifton.
      const end = t.findIndex((w, i) => i > 1 && STREET_WORDS.has(w));
      if (end > 0) t = t.slice(end + 1);
    }
    words.push(...t);
  }
  const split = splitState(words.filter((w) => !/^\d+$/.test(w)));
  return {
    zip,
    state: (zip && stateOfZip(zip)) || split.state,
    words: new Set(words),
  };
}

function readArea(area) {
  const all = tokens(String(area));
  const words = all.filter((t) => !/^\d+$/.test(t));
  if (words[0] === "all" && words[1] === "of") words.splice(0, 2);
  if (words[0] === "statewide") words.shift();
  const { words: rest, state } = splitState(words);
  return {
    zips: all.filter((t) => /^\d{5}$/.test(t)),
    words: rest,
    state,
    county:
      rest.length > 1 && rest[rest.length - 1] === "county"
        ? rest.slice(0, -1).join(" ")
        : null,
  };
}

/**
 * Whether any service area covers the address. An area can be a ZIP code, a
 * town, a state ("NJ") or a New Jersey county ("Passaic County").
 */
function serviceAreaOverlapsAddress(areas, address) {
  const at = readAddress(address);
  const hasWords = (words) => {
    const long = words.filter((w) => w.length >= 3);
    return long.length > 0 && long.every((w) => at.words.has(w));
  };
  return areas.some((raw) => {
    const area = readArea(raw);
    if (at.zip && area.zips.includes(at.zip)) return true;
    if (area.state && at.state && area.state !== at.state) {
      // "Washington" is a state and also a town in New Jersey.
      return area.words.length === 0 && hasWords(tokens(String(raw)));
    }
    if (area.words.length === 0) {
      return area.zips.length === 0 && area.state !== null && area.state === at.state;
    }
    if (area.county && NJ_COUNTIES[area.county] && at.zip) {
      return inRanges(at.zip, NJ_COUNTIES[area.county]);
    }
    return hasWords(area.words);
  });
}

/** Why an area can't match any address, or null when it looks fine. */
function areaProblem(raw) {
  const area = readArea(raw);
  if (area.zips.length > 0) return null;
  const text = tokens(String(raw)).join(" ");
  if (/^\d+$/.test(text)) return "a ZIP code needs 5 digits";
  if (area.county) {
    return NJ_COUNTIES[area.county] && (!area.state || area.state === "NJ")
      ? null
      : "only New Jersey counties are known. Use towns or ZIP codes";
  }
  if (
    /\b(north|south|central|northern|southern|east|west|eastern|western) (new )?jersey\b/.test(text) ||
    /\b(area|region|metro|tristate|tri state|miles?|radius|nationwide|anywhere|everywhere|surrounding|nearby)\b/.test(text)
  ) {
    return "too vague to match an address. Use a state, county, towns or ZIP codes";
  }
  return null;
}

// ── Emails ─────────────────────────────────────────────────────────────────

const SCREENING_NOTE =
  "This lead comes from a photo screening, not a licensed inspection. " +
  "Confirm the scope on site before you bid. Any dollar amounts are a " +
  "planning range from photos, not a bid.";

function contractorEmail(lead, match) {
  const c = match.contractor;
  const first = (c.name || "").trim().split(/\s+/)[0] || displayName(c);
  return [
    `Hi ${first},`,
    "",
    "A homeowner asked for a quote through First Sign, and you're the " +
      "contractor we picked for it.",
    "",
    SCREENING_NOTE,
    "",
    "HOMEOWNER",
    `Name: ${lead.name}`,
    `Phone: ${lead.phone || "(not given)"}`,
    `Email: ${lead.email || "(not given)"}`,
    `Property: ${lead.address}`,
    `Best time: ${lead.preferredContact || "Anytime"}`,
    "",
    ...fireLines(lead, 1),
    ...reportLines(lead),
    "",
    `Matched on: ${match.matchedTrades.join(", ")}`,
    `Lead id: ${lead.id}`,
    "",
    "Reply to this email to reach the homeowner. After the job, they can " +
      "rate you in First Sign.",
    "",
    "First Sign",
  ].join("\n");
}

function ownerEmail(lead, matches, sentTo, heldBack = [], unchecked = []) {
  const sent =
    sentTo.length > 0
      ? sentTo
          .map((m) => `${displayName(m.contractor)} <${m.contractor.email}>`)
          .join(", ")
      : "nobody";
  const why =
    sentTo.length > 0
      ? ""
      : matches.length > 0
        ? "A contractor matched, but their email didn't send. "
        : lead.trades.length === 0
          ? "The report named no trade to match on. "
          : unchecked.length > 0
            ? "Every contractor that fits is missing a check (see below). "
            : "No active contractor covers these trades at this address. ";
  return [
    `New First Sign lead. Sent to: ${sent}.`,
    why ? `${why}You can pass it on yourself.` : "",
    "",
    "HOMEOWNER",
    `Name: ${lead.name}`,
    `Phone: ${lead.phone || "(not given)"}`,
    `Email: ${lead.email || "(not given)"}`,
    `Property: ${lead.address}`,
    `Best time: ${lead.preferredContact || "Anytime"}`,
    "",
    ...fireLines(lead, sentTo.length),
    ...fireOwnerLines(lead, sentTo),
    ...reportLines(lead),
    "",
    `Trades: ${lead.trades.join(", ") || "(none)"}`,
    `Contractors that matched: ${matches.length}`,
    ...unchecked.map(
      (m) =>
        `Skipped ${displayName(m.contractor)}: no ` +
        `${missingChecks(m.contractor).join(" or ")} on file`,
    ),
    ...heldBack.map(
      (m) =>
        `Moved to the back for low reviews: ${displayName(m.contractor)} ` +
        `(${m.rating.average.toFixed(1)} of 5 from ${m.rating.count})`,
    ),
    `Lead id: ${lead.id}`,
  ]
    .filter((line, i, all) => !(line === "" && all[i - 1] === ""))
    .join("\n");
}

/**
 * Anyone can type a stranger's email into the form, so this email repeats
 * nothing they typed except a plain first name.
 */
function homeownerEmail(lead, contractorsNotified, shown = [], sentTo = []) {
  const typed = lead.name.trim().split(/\s+/)[0];
  const first = /^[\p{L}'’-]{1,30}$/u.test(typed) ? typed : "there";
  const next =
    contractorsNotified > 0
      ? "We sent it to a local contractor who may contact you using the " +
        "details you shared."
      : "We're finding a local contractor for it and will be in touch.";
  return [
    `Hi ${first},`,
    "",
    `We received your quote request. ${next}`,
    "",
    ...shown.flatMap((c, i) => contractorLines(c, sentTo[i].contractor)),
    "Your report is saved in First Sign, on the device you used.",
    "",
    "Didn't ask for this? Someone may have typed your email by mistake. " +
      "Reply to let us know.",
    "",
    "First Sign is a photo screening, not a licensed inspection. Any " +
      "dollar amounts are a planning range, not a bid.",
    "",
    "First Sign",
  ].join("\n");
}

/** Who got the request, for the homeowner's email. */
function contractorLines(shown, contractor) {
  const lines = [
    "YOUR CONTRACTOR",
    shown.name,
    shown.review_count > 0
      ? `First Sign homeowners: ${shown.rating.toFixed(1)} of 5 (${shown.review_count})`
      : "First Sign homeowners: no reviews yet",
    shown.registration
      ? `Registration: ${shown.registration} (we looked it up on ${shown.registration_checked_on})`
      : "Registration: not on file. Ask for it before you hire.",
    shown.insurance_valid_until
      ? `Insurance: certificate on file, valid until ${shown.insurance_valid_until}`
      : "Insurance: not on file. Ask for proof before you hire.",
  ];
  if (contractor.googlePlaceId) {
    lines.push(
      "Google reviews: https://www.google.com/maps/search/?api=1&query=" +
        `${encodeURIComponent(shown.name)}&query_place_id=${contractor.googlePlaceId}`,
    );
  }
  lines.push(
    "",
    "Hiring them is your choice. First Sign doesn't guarantee their work.",
    "After the job, you can rate them in First Sign: open Profile, then " +
      "Your quote requests, on the device you used.",
    "",
  );
  return lines;
}

/** The homeowner's answers about the fire. Empty on other leads. */
function fireLines(lead, sentCount) {
  if (!lead.fire) return [];
  const f = lead.fire;
  return [
    sentCount > 0
      ? "FIRE LEAD (sent to one contractor only)"
      : "FIRE LEAD (not sent to a contractor yet)",
    `Date of the fire: ${f.date || "(not given)"}`,
    `Insurance claim open: ${f.claimOpen || "(not given)"}`,
    `Adjuster assigned: ${f.adjusterAssigned || "(not given)"}`,
    `Anyone living there now: ${f.occupied || "(not given)"}`,
    // parseLead refuses a fire lead without both.
    "Confirmed they own the house: Yes",
    "Agreed to a contractor call: Yes",
    "",
  ];
}

/** Billing and checks, for the owner's copy only. */
function fireOwnerLines(lead, sentTo, now = Date.now()) {
  if (!lead.fire) return [];
  const lines = sentTo.map(
    (m) => `Price: $${fireLeadPrice(m.contractor)} to ${displayName(m.contractor)}`,
  );
  const at = Date.parse(lead.fire.date);
  if (!Number.isNaN(at)) {
    const days = Math.floor((now - at) / 86400000);
    if (days > FIRE_LEAD_MAX_AGE_DAYS) {
      lines.push(
        `The fire was ${days} days ago. Over ${FIRE_LEAD_MAX_AGE_DAYS} days doesn't count as a fire lead.`,
      );
    }
  }
  if (/\bnj\b|new jersey/i.test(lead.address)) {
    lines.push(
      "New Jersey: check that the contractor holds state home improvement contractor registration.",
    );
  }
  return lines.length > 0 ? [...lines, ""] : [];
}

function fireLeadPrice(contractor) {
  return contractor.foundingPilot === true ? FIRE_LEAD_PILOT_PRICE : FIRE_LEAD_PRICE;
}

function reportLines(lead) {
  const lines = [
    "REPORT",
    `Score: ${lead.score === null ? "(not given)" : `${lead.score}/100`}`,
  ];
  if (lead.condition) lines.push(`Condition: ${lead.condition}`);
  if (lead.planningRange) lines.push(lead.planningRange);
  if (lead.planningNote) lines.push(lead.planningNote);
  lines.push(
    `Photos on the homeowner's device: ${lead.photoCount}`,
    "",
    "TOP FINDINGS",
    lead.findings || "(none)",
    "",
    "HOMEOWNER NOTES",
    lead.notes || "(none)",
  );
  return lines;
}

/** Sends one plain-text email through Resend. Returns true on success. */
async function sendEmail(env, message) {
  const payload = {
    ...message,
    subject: message.subject.replace(/[\r\n]+/g, " "),
  };
  if (!payload.reply_to) delete payload.reply_to;
  try {
    const res = await fetch(RESEND_API, {
      method: "POST",
      headers: {
        authorization: `Bearer ${env.RESEND_API_KEY}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(payload),
    });
    if (res.ok) return true;
    console.log("email failed", res.status, (await res.text()).slice(0, 300));
    return false;
  } catch (e) {
    console.log("email failed", String(e));
    return false;
  }
}

// ── Helpers ────────────────────────────────────────────────────────────────

function missingSetup(env) {
  const missing = [];
  if (!env.LEADS) missing.push("LEADS");
  for (const key of ["RESEND_API_KEY", "FROM_EMAIL", "OWNER_EMAIL"]) {
    if (!env[key] || String(env[key]).trim() === "") missing.push(key);
  }
  return missing;
}

function health(env) {
  return {
    ok: true,
    service: "first-sign-leads",
    missing_setup: missingSetup(env),
    admin_token_set: Boolean((env.ADMIN_TOKEN || "").trim()),
    reviews_need_approval: true,
    google_reviews_set: Boolean((env.GOOGLE_PLACES_API_KEY || "").trim()),
  };
}

/** A real calendar day written YYYY-MM-DD. */
function isDay(value) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) return false;
  const at = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(at.getTime()) && at.toISOString().startsWith(value);
}

function isEmail(value) {
  return /^[^\s@<>,;]+@[^\s@<>,;]+\.[^\s@<>,;]+$/.test(String(value || ""));
}

function displayName(c) {
  return (c.companyName || "").trim() || (c.name || "").trim() || "Contractor";
}

function positiveInt(value, fallback) {
  const n = Number.parseInt(String(value ?? ""), 10);
  return Number.isFinite(n) && n > 0 ? n : fallback;
}

function sameText(a, b) {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    diff |= (x[i] || 0) ^ (y[i] || 0);
  }
  return diff === 0;
}

async function readLimited(request, maxBytes) {
  const declared = Number(request.headers.get("content-length") || "0");
  if (declared > maxBytes) return null;
  const buf = await request.arrayBuffer();
  if (buf.byteLength > maxBytes) return null;
  return new TextDecoder().decode(buf);
}

function corsHeaders(env) {
  const allowed = (env.ALLOWED_ORIGIN || "").trim();
  return {
    "access-control-allow-origin": allowed === "" ? "*" : allowed,
    "access-control-allow-methods": "GET, POST, PUT, OPTIONS",
    "access-control-allow-headers": "content-type, authorization",
    "access-control-max-age": "86400",
  };
}

function json(status, data, cors) {
  const headers = new Headers(cors);
  headers.set("content-type", "application/json");
  return new Response(JSON.stringify(data), { status, headers });
}

// Errors carry an "error" string, which the app shows in its red note.
function error(status, message, cors) {
  return json(status, { ok: false, error: message }, cors);
}

// For server/lead-router-worker.test.mjs. The Worker itself only uses the
// default export above.
export const testing = {
  TRADES,
  parseLead,
  parseContractors,
  normalizeTrade,
  matchContractors,
  serviceAreaOverlapsAddress,
  areaProblem,
  visitorAddress,
  forgetMemory: () => {
    inMemory.clear();
    turnsInMemory.clear();
  },
  contractorEmail,
  ownerEmail,
  homeownerEmail,
  fireOwnerLines,
  publicContractor,
  missingChecks,
  isEmail,
};
