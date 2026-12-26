// Tests for the lead server. Run with: node --test server/*.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import worker, { testing } from "./lead-router-worker.js";

const { matchContractors, parseContractors, parseLead, serviceAreaOverlapsAddress } =
  testing;

// A stand-in for Cloudflare KV, kept in memory.
function fakeKv(initial = {}) {
  const store = new Map(Object.entries(initial));
  return {
    store,
    async get(key, type) {
      if (!store.has(key)) return null;
      const v = store.get(key);
      return type === "json" ? JSON.parse(v) : v;
    },
    async put(key, value) {
      store.set(key, value);
    },
  };
}

const roofer = {
  id: "c-roof",
  name: "Rita Roofer",
  companyName: "Peach Roofing",
  trades: ["roofing"],
  serviceAreas: ["Atlanta", "30301"],
  email: "rita@peachroofing.test",
  isActive: true,
};
const nationalRoofer = {
  id: "c-nat",
  name: "Nate",
  companyName: "Anywhere Roofs",
  trades: ["roofing"],
  serviceAreas: [],
  email: "nate@anywhere.test",
  isActive: true,
};
const painter = {
  id: "c-paint",
  name: "Pat",
  trades: ["paint"],
  serviceAreas: ["Atlanta"],
  email: "pat@paint.test",
  isActive: true,
};

function env(overrides = {}) {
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
  assert.deepEqual(await put.json(), { ok: true, saved: 2, active: 1 });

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
