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

  const today = new Date().toISOString().slice(0, 10);
  const countKey = `count:${today}`;
  const count = Number((await env.LEADS.get(countKey)) || "0");
  if (count >= positiveInt(env.MAX_LEADS_PER_DAY, 30)) {
    return error(
      429,
      "We've had a lot of requests today. Please try again tomorrow.",
      cors,
    );
  }

  const contractors = await loadContractors(env);
  const limit = lead.fire ? 1 : positiveInt(env.MAX_CONTRACTORS_PER_LEAD, 1);
  // Nobody gets a lead until their registration and insurance are on file.
  const fits = matchContractors(contractors, lead.trades, lead.address);
  const unchecked = fits.filter((m) => missingChecks(m.contractor).length > 0);
  const { matches, heldBack } = await rankByReviews(
    env,
    fits.filter((m) => missingChecks(m.contractor).length === 0),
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

  await env.LEADS.put(countKey, String(count + 1), {
    expirationTtl: 3 * 24 * 60 * 60,
  });
  await env.LEADS.put(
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

  // One review per property and contractor: a new one replaces the old.
  const key = `${await reviewPrefix(contractor.id)}${known.home}`;
  await env.LEADS.put(
    key,
    JSON.stringify({
      contractor_id: contractor.id,
      lead_id: known.lead_id,
      stars,
      comment,
      at: new Date().toISOString(),
    }),
    { metadata: { stars } },
  );
  await env.LEADS.put(
    `review-token:${token}`,
    JSON.stringify({ ...known, saves: known.saves + 1 }),
    { expirationTtl: LEAD_RECORD_TTL_SECONDS },
  );
  await sendEmail(env, {
    from: env.FROM_EMAIL.trim(),
    to: [env.OWNER_EMAIL.trim()],
    subject: `Review: ${stars} of 5 for ${contractor.name}`,
    text: [
      `A homeowner rated ${contractor.name} ${stars} of 5.`,
      "",
      "COMMENT (only you see this)",
      comment || "(none)",
      "",
      `Lead id: ${known.lead_id}`,
      "If this review is fake, delete this key in Cloudflare KV:",
      key,
    ].join("\n"),
  });
  return json(200, { ok: true }, cors);
}

async function reviewPrefix(contractorId) {
  return `review:${await shortHash(contractorId)}:`;
}

/** A contractor's First Sign reviews: { average, count }. */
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
  const lead = {
    id: str("lead_id", 100),
    name: str("name", 120),
    phone: str("phone", 40),
    email: str("email", 200),
    address: str("property_address", 300),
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

// ── Matching (same rules as lib/services/contractor_matching.dart) ─────────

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

/**
 * Whole-word overlap between service areas and an address. A 5-digit ZIP
 * matches as a whole token. Otherwise every word of 3+ letters in the area
 * must appear in the address, so "New York" doesn't match "Newark".
 */
function serviceAreaOverlapsAddress(areas, address) {
  const addressTokens = new Set(tokens(address));
  if (addressTokens.size === 0) return false;
  for (const raw of areas) {
    const areaTokens = tokens(String(raw));
    if (areaTokens.length === 0) continue;
    if (areaTokens.some((t) => isZip(t) && addressTokens.has(t))) return true;
    const words = areaTokens.filter(
      (t) => !isZip(t) && !/^\d+$/.test(t) && t.length >= 3,
    );
    if (words.length > 0 && words.every((w) => addressTokens.has(w))) {
      return true;
    }
  }
  return false;
}

function tokens(text) {
  return text
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, " ")
    .split(/\s+/)
    .filter((t) => t !== "");
}

function isZip(t) {
  return /^\d{5}$/.test(t) || /^\d{9}$/.test(t);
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

function homeownerEmail(lead, contractorsNotified, shown = [], sentTo = []) {
  const first = lead.name.trim().split(/\s+/)[0] || "there";
  const next =
    contractorsNotified > 0
      ? "We sent it to a local contractor who may contact you using the " +
        "details you shared."
      : "We're finding a local contractor for it and will be in touch.";
  return [
    `Hi ${first},`,
    "",
    `We received your quote request for ${lead.address}. ${next}`,
    "",
    ...shown.flatMap((c, i) => contractorLines(c, sentTo[i].contractor)),
    ...reportLines(lead),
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
  const payload = { ...message };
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
  contractorEmail,
  ownerEmail,
  homeownerEmail,
  fireOwnerLines,
  publicContractor,
  missingChecks,
  isEmail,
};
