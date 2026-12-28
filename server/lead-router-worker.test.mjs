// Tests for the lead server. Run with: node --test server/*.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import worker, { testing } from "./lead-router-worker.js";

const { matchContractors, parseContractors, parseLead, serviceAreaOverlapsAddress } =
  testing;

// A stand-in for Cloudflare KV, kept in memory.
function fakeKv(initial = {}) {
  const store = new Map(Object.entries(initial));
  const meta = new Map();
  return {
    store,
    async get(key, type) {
      if (!store.has(key)) return null;
      const v = store.get(key);
      return type === "json" ? JSON.parse(v) : v;
    },
    async put(key, value, options = {}) {
      store.set(key, value);
      meta.set(key, options.metadata);
    },
    async delete(key) {
      store.delete(key);
      meta.delete(key);
    },
    async list({ prefix }) {
      const keys = [...store.keys()].filter((k) => k.startsWith(prefix));
      return { keys: keys.map((name) => ({ name, metadata: meta.get(name) })) };
    },
  };
}

const checks = {
  registrationNumber: "13VH00000000",
  registrationCheckedOn: "2026-12-01",
  insuranceValidUntil: "2999-01-31",
};
const roofer = {
  id: "c-roof",
  name: "Rita Roofer",
  companyName: "Peach Roofing",
  trades: ["roofing"],
  serviceAreas: ["Atlanta", "30301"],
  email: "rita@peachroofing.test",
  isActive: true,
  ...checks,
};
const nationalRoofer = {
  id: "c-nat",
  name: "Nate",
  companyName: "Anywhere Roofs",
  trades: ["roofing"],
  serviceAreas: [],
  email: "nate@anywhere.test",
  isActive: true,
  ...checks,
};
const painter = {
  id: "c-paint",
  name: "Pat",
  trades: ["paint"],
  serviceAreas: ["Atlanta"],
  email: "pat@paint.test",
  isActive: true,
  ...checks,
};

function env(overrides = {}) {
  testing.forgetMemory();
  return {
    LEADS: fakeKv({
      contractors: JSON.stringify([painter, nationalRoofer, roofer]),
    }),
    RESEND_API_KEY: "re_test",
    FROM_EMAIL: "First Sign <leads@firstsign.test>",
    OWNER_EMAIL: "owner@firstsign.test",
    ADMIN_TOKEN: "admin-secret",
    ...overrides,
  };
}

const leadBody = {
  lead_id: "lead_1",
  name: "Ada Lovelace",
  phone: "5551234567",
  email: "ada@example.com",
  property_address: "123 Peachtree St, Atlanta, GA 30301",
  preferred_contact: "Anytime",
  homeowner_notes: "Prefer morning calls",
  report_score: 62,
  condition_label: "Needs attention",
  top_findings: "1. [High] Missing shingles @ Front slope",
  planning_range: "Planning range: $1,500 – $4,000",
  findings_count: 1,
  photo_count: 6,
  trades: ["roofing"],
  _gotcha: "",
};

// Replaces fetch so emails are recorded instead of sent.
function captureEmails(status = 200) {
  const sent = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url, init) => {
    assert.equal(url, "https://api.resend.com/emails");
    assert.equal(init.headers.authorization, "Bearer re_test");
    const body = JSON.parse(init.body);
    const code = typeof status === "function" ? status(body) : status;
    sent.push(body);
    return new Response(JSON.stringify({ id: "x" }), { status: code });
  };
  return { sent, restore: () => (globalThis.fetch = original) };
}

function post(body, path = "/leads") {
  return new Request(`https://leads.example.workers.dev${path}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
}

test("a lead goes to the one best matching roofer, the owner and the homeowner", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    const res = await worker.fetch(post(leadBody), e);
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.ok, true);
    assert.equal(data.contractors_matched, 2);
    assert.equal(data.contractors_notified, 1);
    assert.equal(data.owner_notified, true);
    assert.equal(data.homeowner_confirmed, true);

    const to = mail.sent.map((m) => m.to[0]);
    // The local roofer beats the national one; the painter doesn't match.
    assert.deepEqual(to, [
      "rita@peachroofing.test",
      "owner@firstsign.test",
      "ada@example.com",
    ]);
    const toRoofer = mail.sent[0];
    assert.equal(toRoofer.reply_to, "ada@example.com");
    assert.match(toRoofer.text, /Ada Lovelace/);
    assert.match(toRoofer.text, /5551234567/);
    assert.match(toRoofer.text, /not a licensed inspection/);
    assert.match(mail.sent[1].subject, /Lead sent to Peach Roofing/);

    // The record keeps who got the lead, without phone or email.
    const record = [...e.LEADS.store.entries()].find(([k]) =>
      k.startsWith("lead:"),
    );
    assert.ok(record);
    const saved = JSON.parse(record[1]);
    assert.deepEqual(saved.sent_to, ["c-roof"]);
    assert.ok(!record[1].includes("5551234567"));
    assert.ok(!record[1].includes("ada@example.com"));
  } finally {
    mail.restore();
  }
});

test("sending the same lead again doesn't email anyone twice", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await worker.fetch(post(leadBody), e);
    const before = mail.sent.length;
    const res = await worker.fetch(post(leadBody), e);
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.duplicate, true);
    assert.equal(data.contractors_notified, 1);
    assert.equal(mail.sent.length, before);
  } finally {
    mail.restore();
  }
});

test("MAX_CONTRACTORS_PER_LEAD can send a lead to more than one roofer", async () => {
  const mail = captureEmails();
  try {
    const res = await worker.fetch(
      post(leadBody),
      env({ MAX_CONTRACTORS_PER_LEAD: "2" }),
    );
    const data = await res.json();
    assert.equal(data.contractors_notified, 2);
    assert.deepEqual(
      mail.sent.slice(0, 2).map((m) => m.to[0]),
      ["rita@peachroofing.test", "nate@anywhere.test"],
    );
  } finally {
    mail.restore();
  }
});

test("with no match, only the owner gets the lead and the app still succeeds", async () => {
  const mail = captureEmails();
  try {
    const res = await worker.fetch(
      post({ ...leadBody, trades: ["foundation"] }),
      env(),
    );
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.contractors_notified, 0);
    assert.deepEqual(
      mail.sent.map((m) => m.to[0]),
      ["owner@firstsign.test", "ada@example.com"],
    );
    assert.match(mail.sent[0].subject, /no contractor yet/);
    assert.match(mail.sent[0].text, /No active contractor covers/);
    assert.match(mail.sent[1].text, /finding a local contractor/);
  } finally {
    mail.restore();
  }
});

test("when every email fails, the app is told to try again and nothing is saved", async () => {
  const mail = captureEmails(500);
  try {
    const e = env();
    const res = await worker.fetch(post(leadBody), e);
    assert.equal(res.status, 502);
    const data = await res.json();
    assert.match(data.error, /try again/);
    assert.ok(![...e.LEADS.store.keys()].some((k) => k.startsWith("lead:")));
  } finally {
    mail.restore();
  }
});

test("a roofer email still counts when only the owner copy fails", async () => {
  const mail = captureEmails((body) =>
    body.to[0] === "owner@firstsign.test" ? 500 : 200,
  );
  try {
    const res = await worker.fetch(post(leadBody), env());
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.contractors_notified, 1);
    assert.equal(data.owner_notified, false);
  } finally {
    mail.restore();
  }
});

test("HOMEOWNER_CONFIRMATION off skips the homeowner email", async () => {
  const mail = captureEmails();
  try {
    await worker.fetch(post(leadBody), env({ HOMEOWNER_CONFIRMATION: "off" }));
    assert.ok(!mail.sent.some((m) => m.to[0] === "ada@example.com"));
  } finally {
    mail.restore();
  }
});

test("a filled honeypot sends nothing", async () => {
  const mail = captureEmails();
  try {
    const res = await worker.fetch(post({ ...leadBody, _gotcha: "bot" }), env());
    assert.equal(res.status, 200);
    assert.equal(mail.sent.length, 0);
  } finally {
    mail.restore();
  }
});

test("the daily limit stops new leads", async () => {
  const mail = captureEmails();
  try {
    const today = new Date().toISOString().slice(0, 10);
    const e = env({ MAX_LEADS_PER_DAY: "2" });
    e.LEADS.store.set(`count:${today}`, "2");
    const res = await worker.fetch(post(leadBody), e);
    assert.equal(res.status, 429);
    assert.equal(mail.sent.length, 0);
  } finally {
    mail.restore();
  }
});

test("a server that isn't set up says so instead of dropping the lead", async () => {
  const res = await worker.fetch(post(leadBody), env({ RESEND_API_KEY: "" }));
  assert.equal(res.status, 503);
  const health = await (
    await worker.fetch(new Request("https://x.test/"), env({ FROM_EMAIL: "" }))
  ).json();
  assert.deepEqual(health.missing_setup, ["FROM_EMAIL"]);
});

test("bad quote requests are refused with a reason", () => {
  assert.equal(parseLead({ ...leadBody, name: "" }).ok, false);
  assert.equal(parseLead({ ...leadBody, property_address: " " }).ok, false);
  assert.equal(parseLead({ ...leadBody, email: "nope" }).ok, false);
  assert.equal(parseLead({ ...leadBody, email: "", phone: "" }).ok, false);
  assert.equal(parseLead([]).ok, false);
  const ok = parseLead({ ...leadBody, trades: ["Roofer", "roofing", "laser"] });
  assert.deepEqual(ok.lead.trades, ["roofing"]);
});

test("the contractor list needs the admin password", async () => {
  const e = env();
  const noAuth = await worker.fetch(
    new Request("https://x.test/contractors"),
    e,
  );
  assert.equal(noAuth.status, 401);
  const wrong = await worker.fetch(
    new Request("https://x.test/contractors", {
      headers: { authorization: "Bearer guess" },
    }),
    e,
  );
  assert.equal(wrong.status, 401);
  const unset = await worker.fetch(
    new Request("https://x.test/contractors", {
      headers: { authorization: "Bearer " },
    }),
    env({ ADMIN_TOKEN: "" }),
  );
  assert.equal(unset.status, 401);
});

test("PUT replaces the shared list and GET reads it back", async () => {
  const e = env();
  const list = [
    {
      id: "c1",
      name: "Rita",
      companyName: "Peach Roofing",
      trades: ["Roofing", "gutter cleaning"],
      serviceAreas: ["Atlanta", " "],
      email: "rita@peachroofing.test",
      isActive: true,
      createdAt: "2026-12-01T00:00:00.000",
    },
    { id: "c2", name: "Old", trades: ["paint"], email: "old@x.test", isActive: false },
  ];
  const put = await worker.fetch(
    new Request("https://x.test/contractors", {
      method: "PUT",
      headers: { authorization: "Bearer admin-secret" },
      body: JSON.stringify(list),
    }),
    e,
  );
  assert.equal(put.status, 200);
  assert.deepEqual(await put.json(), {
      ok: true,
      saved: 2,
      active: 1,
      area_warnings: [],
      no_leads_yet: [
        "Peach Roofing: no checked registration or current insurance on file",
      ],
    });

  const get = await worker.fetch(
    new Request("https://x.test/contractors", {
      headers: { authorization: "Bearer admin-secret" },
    }),
    e,
  );
  const { contractors } = await get.json();
  assert.deepEqual(contractors[0].trades, ["roofing", "gutters"]);
  assert.deepEqual(contractors[0].serviceAreas, ["Atlanta"]);
  assert.equal(contractors[1].isActive, false);
});

test("contractor lists with mistakes are refused with a reason", () => {
  assert.match(parseContractors({}).message, /list/);
  assert.match(
    parseContractors([{ name: "A", trades: ["roofing"], email: "bad" }]).message,
    /A needs a valid email/,
  );
  assert.match(
    parseContractors([{ name: "A", trades: [], email: "a@x.test" }]).message,
    /at least one trade/,
  );
  assert.match(
    parseContractors([
      { id: "same", name: "A", trades: ["roofing"], email: "a@x.test" },
      { id: "same", name: "B", trades: ["roofing"], email: "b@x.test" },
    ]).message,
    /share the id/,
  );
});

test("matching follows the app's rules", () => {
  const address = "123 Peachtree St, Atlanta, GA 30301";
  const general = { ...roofer, id: "g", trades: ["general"], companyName: "Handy" };
  const inactive = { ...roofer, id: "off", isActive: false };
  const m = matchContractors(
    [general, inactive, nationalRoofer, roofer],
    ["roofing"],
    address,
  );
  // Same scores as the app: a local generalist ranks above a roofer with no
  // service area, and both rank below the local roofer.
  assert.deepEqual(
    m.map((x) => x.contractor.id),
    ["c-roof", "g", "c-nat"],
  );
  assert.deepEqual(m[1].matchedTrades, ["general"]);
  assert.deepEqual(matchContractors([roofer], [], address), []);
  // A local roofer doesn't get leads from another city.
  assert.deepEqual(
    matchContractors([roofer], ["roofing"], "9 Main St, Dallas, TX 75201"),
    [],
  );
});

test("service areas match whole words and ZIP codes", () => {
  assert.equal(serviceAreaOverlapsAddress(["New York"], "1 Broad St, Newark, NJ"), false);
  assert.equal(
    serviceAreaOverlapsAddress(["New York"], "1 Broad St, New York, NY 10004"),
    true,
  );
  assert.equal(serviceAreaOverlapsAddress(["30301"], "Atlanta GA 30301"), true);
  assert.equal(serviceAreaOverlapsAddress(["30301"], "Atlanta GA 303011"), false);
  assert.equal(serviceAreaOverlapsAddress(["North Austin"], "North Main St, Dallas"), false);
});

const restorer = (id, extra = {}) => ({
  id,
  name: id,
  trades: ["restoration"],
  serviceAreas: ["Totowa"],
  email: `${id}@restore.test`,
  isActive: true,
  ...checks,
  ...extra,
});
const fireBody = {
  ...leadBody,
  lead_id: "lead_fire",
  property_address: "1 Main St, Totowa, NJ 07512",
  trades: ["roofing"],
  lead_type: "fire",
  fire_date: "2020-01-01",
  insurance_claim_open: "Yes",
  adjuster_assigned: "No",
  occupied: "No",
  owner_confirmed: true,
  call_confirmed: true,
};

test("a fire lead goes to one restoration contractor, even if two may share", async () => {
  const mail = captureEmails();
  try {
    const e = env({ MAX_CONTRACTORS_PER_LEAD: "3" });
    const { contractors } = parseContractors([
      { ...roofer, serviceAreas: [] },
      { ...nationalRoofer, trades: ["general"] },
      restorer("a-pilot", { foundingPilot: true }),
      restorer("b"),
    ]);
    await e.LEADS.put("contractors", JSON.stringify(contractors));
    const data = await (await worker.fetch(post(fireBody), e)).json();
    assert.equal(data.contractors_notified, 1);
    assert.equal(mail.sent[0].to[0], "a-pilot@restore.test");
    assert.match(mail.sent[0].subject, /FIRE lead/);
    assert.match(mail.sent[0].text, /Insurance claim open: Yes/);
    assert.match(mail.sent[0].text, /Agreed to a contractor call: Yes/);
    assert.doesNotMatch(mail.sent[0].text, /Price:/);
    const owner = mail.sent[1].text;
    assert.match(owner, /Price: \$175/);
    assert.match(owner, /FIRE LEAD \(sent to one contractor only\)/);
    assert.match(owner, /Over 30 days/);
    assert.match(owner, /home improvement contractor registration/);
    const [, saved] = [...e.LEADS.store.entries()].find(([k]) => k.startsWith("lead:"));
    assert.equal(JSON.parse(saved).lead_type, "fire");
    assert.equal(JSON.parse(saved).price_usd, 175);
  } finally {
    mail.restore();
  }
});

test("a fire lead is refused until both confirmations are given", async () => {
  const mail = captureEmails();
  try {
    for (const missing of [
      { owner_confirmed: false },
      { call_confirmed: undefined },
      { owner_confirmed: "false" },
    ]) {
      const e = env();
      const res = await worker.fetch(post({ ...fireBody, ...missing }), e);
      assert.equal(res.status, 400);
      assert.equal([...e.LEADS.store.keys()].some((k) => k.startsWith("lead:")), false);
    }
    assert.equal(mail.sent.length, 0);
  } finally {
    mail.restore();
  }
});

test("a fire lead with no restoration contractor goes to nobody but the owner", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    const data = await (
      await worker.fetch(post({ ...fireBody, property_address: leadBody.property_address }), e)
    ).json();
    assert.equal(data.contractors_notified, 0);
    assert.equal(mail.sent[0].to[0], "owner@firstsign.test");
    assert.match(mail.sent[0].subject, /^FIRE · Lead with no contractor yet/);
    assert.match(mail.sent[0].text, /FIRE LEAD \(not sent to a contractor yet\)/);
  } finally {
    mail.restore();
  }
});

// ── Reviews ────────────────────────────────────────────────────────────────

const read = async (res) => ({ status: res.status, body: await res.json() });

// Sends one lead per home, then rates whoever got it.
async function rateFrom(e, homes, stars, approve = true) {
  const got = [];
  for (const [i, address] of homes.entries()) {
    const lead = await read(
      await worker.fetch(
        post({ ...leadBody, lead_id: `r_${stars}_${i}`, property_address: address }),
        e,
      ),
    );
    const c = lead.body.contractors[0];
    got.push(c);
    const res = await worker.fetch(
      post(
        {
          review_token: lead.body.review_token,
          contractor_id: c.id,
          stars,
          comment: "Left a mess",
          job_done: true,
        },
        "/reviews",
      ),
      e,
    );
    assert.equal(res.status, 200);
    if (approve) await decideAll(e, "approve");
  }
  return got;
}

const decide = (e, id, decision) =>
  worker.fetch(
    new Request(`https://leads.example.workers.dev/reviews/decide?id=${id}`, {
      method: decision ? "POST" : "GET",
      body: decision ? new URLSearchParams({ decision }) : undefined,
    }),
    e,
  );
const pendingIds = (e) =>
  [...e.LEADS.store.keys()]
    .filter((k) => k.startsWith("review-pending:"))
    .map((k) => k.slice("review-pending:".length));
async function decideAll(e, decision) {
  for (const id of pendingIds(e)) {
    assert.equal((await decide(e, id, decision)).status, 200);
  }
}
const homes = [1, 2, 3].map((n) => `${n} Peachtree St, Atlanta, GA 30301`);

test("three low reviews move a contractor behind the others", async () => {
  const mail = captureEmails();
  try {
    const e = env({ MAX_LEADS_PER_VISITOR: "50" });
    // Two low reviews aren't enough to act on.
    await rateFrom(e, homes.slice(0, 2), 1);
    const third = await rateFrom(e, homes.slice(2), 1);
    assert.equal(third[0].id, "c-roof");
    assert.equal(third[0].rating, 1);
    assert.equal(third[0].review_count, 2);

    mail.sent.length = 0;
    const next = await read(
      await worker.fetch(
        post({ ...leadBody, lead_id: "after", property_address: "9 Elm, Atlanta 30301" }),
        e,
      ),
    );
    assert.equal(next.body.contractors[0].id, "c-nat");
    assert.equal(next.body.contractors[0].review_count, 0);
    const owner = mail.sent.find((m) => m.to[0] === "owner@firstsign.test");
    assert.match(owner.text, /low reviews: Peach Roofing \(1\.0 of 5 from 3\)/);

    // Still offered the lead when nobody else covers it.
    await e.LEADS.put("contractors", JSON.stringify([roofer]));
    const only = await read(await worker.fetch(post({ ...leadBody, lead_id: "only" }), e));
    assert.equal(only.body.contractors[0].id, "c-roof");
  } finally {
    mail.restore();
  }
});

test("one home counts once, however many times it rates", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await rateFrom(e, [homes[0], homes[0].toUpperCase(), homes[0]], 1);
    const res = await read(await worker.fetch(post({ ...leadBody, lead_id: "x" }), e));
    assert.equal(res.body.contractors[0].id, "c-roof");
    assert.equal(res.body.contractors[0].review_count, 1);
  } finally {
    mail.restore();
  }
});

test("only a homeowner whose request went to the contractor can rate them", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    const lead = await read(await worker.fetch(post(leadBody), e));
    const good = {
      review_token: lead.body.review_token,
      contractor_id: "c-roof",
      stars: 5,
      comment: "Great",
      job_done: true,
    };
    const send = async (change) =>
      (await worker.fetch(post({ ...good, ...change }, "/reviews"), e)).status;
    assert.equal(await send({ review_token: crypto.randomUUID() }), 403);
    assert.equal(await send({ review_token: "" }), 403);
    assert.equal(await send({ contractor_id: "c-nat" }), 403);
    assert.equal(await send({ stars: 6 }), 400);
    assert.equal(await send({ stars: 4.5 }), 400);
    assert.equal(await send({ job_done: false }), 400);

    mail.sent.length = 0;
    for (let i = 0; i < 5; i++) assert.equal(await send({}), 200);
    assert.equal(await send({}), 429);
    assert.equal(mail.sent.length, 5);
    assert.deepEqual(mail.sent[0].to, ["owner@firstsign.test"]);
    assert.match(mail.sent[0].text, /Great/);
  } finally {
    mail.restore();
  }
});

test("the homeowner sees the checks, and never the contractor's contact details", async () => {
  const checked = {
    ...roofer,
    phone: "404-555-0100",
    registrationNumber: "13VH00000000",
    registrationCheckedOn: "2026-12-01",
    insuranceValidUntil: "2999-01-31",
    googlePlaceId: "ChIJexample_place-id",
  };
  const parsed = parseContractors([checked]);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.contractors[0].googlePlaceId, "ChIJexample_place-id");

  const mail = captureEmails();
  const resend = globalThis.fetch;
  let googleCalls = 0;
  globalThis.fetch = async (url, init) => {
    if (String(url).startsWith("https://places.googleapis.com/")) {
      googleCalls++;
      assert.equal(init.headers["x-goog-api-key"], "g-key");
      return Response.json({ rating: 4.7, userRatingCount: 123 });
    }
    return resend(url, init);
  };
  try {
    const e = env({
      GOOGLE_PLACES_API_KEY: "g-key",
      LEADS: fakeKv({ contractors: JSON.stringify(parsed.contractors) }),
    });
    const { body } = await read(await worker.fetch(post(leadBody), e));
    assert.deepEqual(body.contractors, [
      {
        id: "c-roof",
        name: "Peach Roofing",
        review_count: 0,
        registration: "13VH00000000",
        registration_checked_on: "2026-12-01",
        insurance_valid_until: "2999-01-31",
        google: { rating: 4.7, review_count: 123 },
      },
    ]);
    assert.equal(googleCalls, 1);
    const stored = [...e.LEADS.store.values()].join("\n");
    assert.doesNotMatch(stored, /"rating":4\.7|"review_count":123|"google"/, "Google data was stored");

    const homeowner = mail.sent.find((m) => m.to[0] === "ada@example.com");
    assert.match(homeowner.text, /Peach Roofing/);
    assert.match(homeowner.text, /query_place_id=ChIJexample_place-id/);
    assert.doesNotMatch(homeowner.text, /4\.7|404-555-0100|rita@/);
  } finally {
    globalThis.fetch = resend;
    mail.restore();
  }
});

test("a failing Google lookup never blocks the request", async () => {
  const mail = captureEmails();
  const resend = globalThis.fetch;
  globalThis.fetch = async (url, init) => {
    if (String(url).includes("googleapis")) throw new Error("down");
    return resend(url, init);
  };
  try {
    const list = [{ ...roofer, googlePlaceId: "ChIJexample_place-id" }];
    const e = env({
      GOOGLE_PLACES_API_KEY: "g-key",
      LEADS: fakeKv({ contractors: JSON.stringify(list) }),
    });
    const { status, body } = await read(await worker.fetch(post(leadBody), e));
    assert.equal(status, 200);
    assert.equal(body.contractors[0].google, undefined);
  } finally {
    globalThis.fetch = resend;
    mail.restore();
  }
});

test("a request still goes out when ratings can't be read", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    e.LEADS.list = async () => {
      throw new Error("limit reached");
    };
    const { status, body } = await read(await worker.fetch(post(leadBody), e));
    assert.equal(status, 200);
    assert.equal(body.contractors[0].id, "c-roof");
  } finally {
    mail.restore();
  }
});

test("checks that are out of date or unfinished aren't shown", () => {
  const shown = testing.publicContractor(
    { ...roofer, registrationCheckedOn: "", insuranceValidUntil: "2026-01-01" },
    { average: null, count: 0 },
    "2026-12-26",
  );
  assert.deepEqual(shown, { id: "c-roof", name: "Peach Roofing", review_count: 0 });
  const bad = parseContractors([{ ...roofer, insuranceValidUntil: "2026-02-31" }]);
  assert.match(bad.message, /insuranceValidUntil/);
});

test("nobody gets a lead until registration and insurance are both on file", async () => {
  const day = (offset) =>
    new Date(Date.now() + offset * 86400000).toISOString().slice(0, 10);
  const { registrationCheckedOn, ...neverChecked } = checks;
  const { insuranceValidUntil, ...uninsured } = checks;
  const cases = [
    [{}, false],
    [neverChecked, false],
    [uninsured, false],
    [{ ...checks, insuranceValidUntil: day(-1) }, false],
    [{ ...checks, insuranceValidUntil: day(0) }, true],
    [checks, true],
  ];
  for (const [onFile, gets] of cases) {
    const bare = { id: "c1", name: "Rita", trades: ["roofing"], email: "rita@r.test" };
    const mail = captureEmails();
    try {
      const e = env({
        LEADS: fakeKv({ contractors: JSON.stringify([{ ...bare, ...onFile }]) }),
      });
      const { status, body } = await read(await worker.fetch(post(leadBody), e));
      assert.equal(status, 200);
      assert.equal(body.contractors_notified, gets ? 1 : 0, JSON.stringify(onFile));
      assert.equal(mail.sent.some((m) => m.to[0] === "rita@r.test"), gets);
      const owner = mail.sent.find((m) => m.to[0] === "owner@firstsign.test");
      assert.equal(/Skipped Rita: no /.test(owner.text), !gets);
    } finally {
      mail.restore();
    }
  }
});

test("a checked contractor gets the lead over a better match without checks", async () => {
  const mail = captureEmails();
  try {
    const better = { ...roofer, insuranceValidUntil: "2020-01-01" };
    const e = env({
      LEADS: fakeKv({ contractors: JSON.stringify([better, nationalRoofer]) }),
    });
    const { body } = await read(await worker.fetch(post(leadBody), e));
    assert.equal(body.contractors[0].id, "c-nat");
    const owner = mail.sent.find((m) => m.to[0] === "owner@firstsign.test");
    assert.match(owner.text, /Skipped Peach Roofing: no current insurance on file/);
  } finally {
    mail.restore();
  }
});

// ── Limits, line breaks and places ─────────────────────────────────────────

const from = (ip, change = {}) => {
  const request = post({ ...leadBody, ...change });
  request.headers.set("cf-connecting-ip", ip);
  return request;
};

test("one visitor can't use up the day for everyone", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    const status = async (ip, n) =>
      (await worker.fetch(from(ip, { lead_id: `v${n}`, email: `p${n}@x.test` }), e)).status;
    for (let i = 0; i < 5; i++) assert.equal(await status("203.0.113.5", i), 200);
    assert.equal(await status("203.0.113.5", 6), 429);
    assert.equal(await status("203.0.113.9", 7), 200);
    // The count survives a restart of the worker.
    testing.forgetMemory();
    assert.equal(await status("203.0.113.5", 8), 429);
    assert.doesNotMatch([...e.LEADS.store.keys()].join(" "), /203\.0\.113/);
  } finally {
    mail.restore();
  }
});

test("a burst sent at the same moment is limited too", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    const all = await Promise.all(
      Array.from({ length: 20 }, (_, i) =>
        worker.fetch(from("203.0.113.5", { lead_id: `b${i}`, email: `b${i}@x.test` }), e),
      ),
    );
    assert.equal(all.filter((r) => r.status === 200).length, 5);
  } finally {
    mail.restore();
  }
});

test("one email address can't be flooded from many connections", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    const got = [];
    for (let i = 0; i < 7; i++) {
      got.push((await worker.fetch(from(`203.0.113.${i}`, { lead_id: `f${i}` }), e)).status);
    }
    assert.deepEqual(got, [200, 200, 200, 200, 200, 429, 429]);
  } finally {
    mail.restore();
  }
});

test("a failed send doesn't use up the visitor's requests", async () => {
  const e = env();
  let mail = captureEmails(500);
  try {
    for (let i = 0; i < 8; i++) {
      assert.equal((await worker.fetch(from("203.0.113.5"), e)).status, 502);
    }
  } finally {
    mail.restore();
  }
  mail = captureEmails();
  try {
    assert.equal((await worker.fetch(from("203.0.113.5"), e)).status, 200);
  } finally {
    mail.restore();
  }
});

test("the owner hears when the day is full", async () => {
  const mail = captureEmails();
  try {
    const e = env({ MAX_LEADS_PER_DAY: "2" });
    for (let i = 0; i < 3; i++) await worker.fetch(from("203.0.113.5", { lead_id: `d${i}` }), e);
    assert.equal(mail.sent.filter((m) => /reached its request limit/.test(m.subject)).length, 1);
  } finally {
    mail.restore();
  }
});

test("a request that went out still succeeds when saving fails", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    e.LEADS.put = async () => {
      throw new Error("limit reached");
    };
    assert.equal((await worker.fetch(post(leadBody), e)).status, 200);
  } finally {
    mail.restore();
  }
});

test("the homeowner email repeats nothing a stranger could have typed", async () => {
  const mail = captureEmails();
  try {
    await worker.fetch(
      post({
        ...leadBody,
        name: "evil.example/win now",
        property_address: "1 evil.example, Atlanta, GA 30301",
        homeowner_notes: "Claim at https://evil.example",
        top_findings: "https://evil.example",
        condition_label: "evil.example",
        planning_range: "evil.example",
        planning_range_note: "evil.example",
        preferred_contact: "evil.example",
      }),
      env(),
    );
    const homeowner = mail.sent.find((m) => m.to[0] === "ada@example.com");
    assert.match(homeowner.text, /^Hi there,/);
    assert.doesNotMatch(homeowner.subject + homeowner.text, /evil/);
  } finally {
    mail.restore();
  }
});

test("a two-line address is joined, and no subject has a line break", async () => {
  const mail = captureEmails();
  try {
    await worker.fetch(
      post({ ...leadBody, property_address: "12 Main St,\r\nAtlanta, GA 30301" }),
      env(),
    );
    assert.equal(mail.sent.length, 3);
    for (const m of mail.sent) assert.doesNotMatch(m.subject, /[\r\n]/);
    assert.match(mail.sent[0].subject, /12 Main St, Atlanta, GA 30301$/);
  } finally {
    mail.restore();
  }
});

test("areas can be states, New Jersey counties, towns and ZIP codes", () => {
  const { serviceAreaOverlapsAddress: covers } = testing;
  const totowa = "1 Main St, Totowa, NJ 07512";
  for (const [area, address, expected] of [
    ["NJ", totowa, true],
    ["New Jersey", totowa, true],
    ["All of NJ", totowa, true],
    ["NJ", "1 Main St, Totowa, New Jersey", true],
    ["NJ", "1 Main St Totowa 07512", true],
    ["NJ", "9 Elm St, Atlanta, GA 30301", false],
    ["GA", "9 Elm St, Atlanta, GA 30301", true],
    ["Passaic County", totowa, true],
    ["Passaic County, NJ", totowa, true],
    ["Bergen County", totowa, false],
    ["Totowa, New Jersey", totowa, true],
    ["Totowa", "1 Main St Totowa NJ", true],
    ["07512", totowa, true],
    ["07511", totowa, false],
    // A street or house number isn't a place.
    ["Clifton", "12 Clifton Ave, Newark, NJ 07104", false],
    ["Clifton", "12 Clifton Ave Newark NJ 07104", false],
    ["Newark", "12 Clifton Ave Newark NJ 07104", true],
    ["Clifton", "Apt 4, 12 Newark Ave, Clifton, NJ 07011", true],
    ["10123", "10123 Main St, Newark, NJ 07104", false],
    // Towns that share a name with a state or with a town elsewhere.
    ["New York", "5 Broad St, Newark, NJ 07102", false],
    ["Washington", "5 Belvidere Ave, Washington, NJ 07882", true],
    ["Newark, DE", "5 Broad St, Newark, NJ 07102", false],
    ["Virginia", "5 High St, Morgantown, WV 26505", false],
  ]) {
    assert.equal(covers([area], address), expected, `${area} / ${address}`);
  }
});

test("areas that can't match are pointed out", () => {
  for (const bad of ["North Jersey", "Newark area", "Fulton County", "7512", "Within 20 miles"]) {
    assert.ok(testing.areaProblem(bad), bad);
  }
  for (const good of ["NJ", "Passaic County", "Totowa", "Newark, NJ 07102", "07512"]) {
    assert.equal(testing.areaProblem(good), null, good);
  }
});

test("a home's IPv6 addresses count as one visitor", () => {
  const visitor = (ip) =>
    testing.visitorAddress(new Request("https://x.test", { headers: { "cf-connecting-ip": ip } }));
  assert.equal(visitor("2001:db8:1:2:aaaa::1"), visitor("2001:db8:1:2:bbbb:1:2:3"));
  assert.notEqual(visitor("2001:db8:1:2::1"), visitor("2001:db8:1:3::1"));
  assert.equal(visitor("203.0.113.5"), "203.0.113.5");
});

// ── Review approval ────────────────────────────────────────────────────────

const ratingOf = async (e, home = "77 Oak St, Atlanta, GA 30301") => {
  const got = await read(
    await worker.fetch(post({ ...leadBody, lead_id: home, property_address: home }), e),
  );
  return got.body.contractors[0];
};

test("a review counts only after the owner approves it", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await rateFrom(e, [homes[0]], 1, false);
    assert.equal((await ratingOf(e)).review_count, 0);

    const email = mail.sent.find((m) => /^Approve review: 1 of 5/.test(m.subject));
    const [id] = pendingIds(e);
    assert.ok(email.text.includes(`https://leads.example.workers.dev/reviews/decide?id=${id}`));

    // Mail apps open links by themselves, so opening one changes nothing.
    const opened = await decide(e, id);
    assert.equal(opened.status, 200);
    assert.match(await opened.text(), /Left a mess/);
    assert.equal(pendingIds(e).length, 1);

    assert.equal((await decide(e, id, "maybe")).status, 400);
    assert.equal((await decide(e, id, "approve")).status, 200);
    const now = await ratingOf(e, "78 Oak St, Atlanta, GA 30301");
    assert.equal(now.review_count, 1);
    assert.equal(now.rating, 1);
    assert.equal((await decide(e, id, "approve")).status, 404);
    assert.equal((await decide(e, "nope")).status, 404);
  } finally {
    mail.restore();
  }
});

test("a rejected review never counts", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await rateFrom(e, [homes[0]], 1, false);
    await decideAll(e, "reject");
    assert.equal(pendingIds(e).length, 0);
    assert.equal((await ratingOf(e)).review_count, 0);
  } finally {
    mail.restore();
  }
});

test("approving an old version doesn't undo a newer one", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await rateFrom(e, [homes[0]], 1, false);
    const [old] = pendingIds(e);
    await new Promise((r) => setTimeout(r, 5));
    await rateFrom(e, [homes[0]], 5, false);
    const newer = pendingIds(e).find((id) => id !== old);
    await decide(e, newer, "approve");
    assert.match(await (await decide(e, old, "approve")).text(), /newer review/);
    assert.equal((await ratingOf(e)).rating, 5);
  } finally {
    mail.restore();
  }
});

test("the approval page shows a comment as plain text", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await e.LEADS.put(
      "review-pending:00000000-0000-4000-8000-000000000000",
      JSON.stringify({
        key: "review:x:y",
        contractor_name: "<b>Bob</b>",
        review: { stars: 5, comment: "<script>alert(1)</script>", lead_id: "\"><img>" },
      }),
    );
    const res = await decide(e, "00000000-0000-4000-8000-000000000000");
    assert.doesNotMatch(await res.text(), /<script|<img|<b>Bob/);
    assert.match(res.headers.get("content-security-policy"), /default-src 'none'/);
  } finally {
    mail.restore();
  }
});

test("a review whose email fails can be sent again", async () => {
  let broken = false;
  const mail = captureEmails(() => (broken ? 500 : 200));
  try {
    const e = env();
    const lead = await read(await worker.fetch(post(leadBody), e));
    const review = {
      review_token: lead.body.review_token,
      contractor_id: "c-roof",
      stars: 5,
      job_done: true,
    };
    broken = true;
    for (let i = 0; i < 6; i++) {
      assert.equal((await worker.fetch(post(review, "/reviews"), e)).status, 502);
    }
    assert.equal(pendingIds(e).length, 0);
    broken = false;
    assert.equal((await worker.fetch(post(review, "/reviews"), e)).status, 200);
  } finally {
    mail.restore();
  }
});

// ── Turns ──────────────────────────────────────────────────────────────────

const twin = { ...roofer, id: "c-twin", companyName: "Zed Roofing", email: "zed@zed.test" };
const winners = async (e, count, change = {}, start = 0) => {
  const out = [];
  for (let i = start; i < start + count; i++) {
    const got = await read(
      await worker.fetch(
        post({ ...leadBody, lead_id: `t${i}`, email: `t${i}@x.test`, property_address: `${i + 1} Oak St, Atlanta, GA 30301`, ...change }),
        e,
      ),
    );
    out.push(got.body.contractors[0].id);
  }
  return out;
};

test("equally good contractors take turns, and a better match still wins", async () => {
  const mail = captureEmails();
  try {
    const e = env();
    await e.LEADS.put("contractors", JSON.stringify([nationalRoofer, twin, roofer]));
    assert.deepEqual(await winners(e, 4), ["c-roof", "c-twin", "c-roof", "c-twin"]);
    // The order survives a restart of the worker.
    testing.forgetMemory();
    assert.deepEqual(await winners(e, 1, {}, 4), ["c-roof"]);
    // Someone new hasn't had a lead yet, so they go first.
    const fresh = { ...twin, id: "c-new", companyName: "New Roofs", email: "new@new.test" };
    await e.LEADS.put("contractors", JSON.stringify([twin, roofer, fresh]));
    assert.deepEqual(await winners(e, 3, {}, 5), ["c-new", "c-twin", "c-roof"]);
  } finally {
    mail.restore();
  }
});

test("a lead that didn't reach a contractor doesn't cost their turn", async () => {
  let broken = true;
  const mail = captureEmails((m) => (broken && m.to[0] === roofer.email ? 500 : 200));
  try {
    const e = env();
    await e.LEADS.put("contractors", JSON.stringify([roofer, twin]));
    await worker.fetch(post(leadBody), e);
    broken = false;
    assert.deepEqual(await winners(e, 2), ["c-roof", "c-twin"]);
  } finally {
    mail.restore();
  }
});
