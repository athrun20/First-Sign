# First Sign lead server setup

The lead server (`server/lead-router-worker.js`) sends each quote request to
the best matching contractor from **one shared contractor list**, so a
homeowner's install doesn't need its own list.

For each request it:

1. Matches active contractors by trade (from the report's top findings) and
   service area (city words or ZIP), with the same rules as the app.
2. Emails the best match (one contractor per lead by default). Their reply
   goes straight to the homeowner.
3. Emails you a copy that says who got the lead, or that nobody matched.
4. Emails the homeowner a short confirmation.
5. Keeps a record of who got each lead (no phone or email in it), for
   billing later. A retry of the same lead never emails anyone twice.

When `LEAD_ROUTER_URL` isn't set, the app keeps using Formspree exactly as
before (see [QUOTE_EMAIL_SETUP.md](QUOTE_EMAIL_SETUP.md)).

## What you need

- A Cloudflare account (free plan is fine). KV free tier: 100,000 reads and
  1,000 writes a day.
- A Resend account (free plan: 3,000 emails a month, 100 a day).
- A domain you own, verified in Resend. Without one, Resend only sends to
  your own address, so contractors and homeowners wouldn't get anything.

## 1. Resend

1. Sign up at resend.com.
2. **Domains → Add domain**, enter your domain (a subdomain such as
   `mail.yourdomain.com` works too), and add the DNS records Resend shows at
   your domain provider. Wait until it says **Verified**.
3. **API Keys → Create API key** with sending access. Copy it.

## 2. Cloudflare

1. **Storage & Databases → KV → Create**, name it `first-sign-leads`.
2. **Workers & Pages → Create → Worker**, name it e.g. `first-sign-leads`,
   deploy, then **Edit code**, paste all of `server/lead-router-worker.js`
   over it and deploy.
3. Worker **Settings → Bindings → Add → KV namespace**: variable name
   `LEADS`, namespace `first-sign-leads`.
4. Worker **Settings → Variables and Secrets**:

   | Name | Type | Value |
   | --- | --- | --- |
   | `RESEND_API_KEY` | Secret | the key from Resend |
   | `ADMIN_TOKEN` | Secret | a long random password you make up |
   | `FROM_EMAIL` | Text | `First Sign <leads@yourdomain.com>` |
   | `OWNER_EMAIL` | Text | your own inbox |

   Optional: `MAX_CONTRACTORS_PER_LEAD` (default `1`), `MAX_LEADS_PER_DAY`
   (default `30`), `HOMEOWNER_CONFIRMATION` (`off` to skip),
   `ALLOWED_ORIGIN` (your web app's address).
5. Open `https://first-sign-leads.<you>.workers.dev/` in a browser. It
   should show `"missing_setup":[]` and `"admin_token_set":true`.

## 3. Contractor list

```powershell
copy server\contractors.example.json contractors.json
notepad contractors.json
.\scripts\upload_contractors.ps1
.\scripts\upload_contractors.ps1 -Show   # read it back
```

`contractors.json` is gitignored. Each contractor needs a name or company,
an email and at least one trade (`roofing`, `siding`, `gutters`,
`foundation`, `paint`, `windows`, `fascia`, `restoration`, `general`). An empty
`serviceAreas` list means they take leads anywhere. Set `isActive` to
`false` to pause someone. Uploading replaces the whole list.

**Fire leads** go only to a contractor with the `restoration` trade (fire and
water restoration), never to roofers or `general`, and always to one
contractor. The server refuses a fire lead unless the homeowner confirmed
that they own the house and agreed to a contractor call. With no `restoration` contractor for the area, you get the lead
yourself. The price ($300, or $175 for a contractor with
`"foundingPilot": true`) is in your copy of the email and in the lead record.

## 4. Point the app at it

In `formspree.env.json`:

```json
"LEAD_ROUTER_URL": "https://first-sign-leads.<you>.workers.dev"
```

Then run as usual:

```powershell
flutter run -d edge --release --dart-define-from-file=formspree.env.json
```

The quote screen then says a local contractor gets the request. Send a test
request with your own details and an address in a contractor's area.

## Tests

```bash
node --test server/*.test.mjs
```
