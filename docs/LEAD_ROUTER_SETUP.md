# First Sign lead server setup

The lead server (`server/lead-router-worker.js`) sends each quote request to
the best matching contractor from **one shared contractor list**, so a
homeowner's install doesn't need its own list.

For each request it:

1. Matches active contractors who have registration and insurance on file, by
   trade (from the report's top findings) and service area (see below).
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

### Service areas

Each entry in `serviceAreas` can be:

- a town: `"Totowa"`
- a ZIP code: `"07512"`
- a whole state: `"NJ"`
- a New Jersey county: `"Passaic County"`

Street names don't count, so a Clifton contractor doesn't get a job on Clifton
Ave in Newark. Something like `"North Jersey"` can't be matched. The upload
script lists any area it can't use. Counties go by the property's ZIP code, so
a ZIP that crosses a county line counts for one county only.

### Checks and reviews

You don't have to vouch for anyone. When a request goes out, the homeowner sees
who got it, in the app and in their confirmation email, with these facts, and
decides for themselves. Add them to a contractor in `contractors.json`:

| Field | What to put there |
| --- | --- |
| `registrationNumber` | their state registration. In New Jersey it starts with `13VH`; look it up on the Division of Consumer Affairs site |
| `registrationCheckedOn` | the day you looked it up, like `2027-01-31`. Without it the number isn't shown |
| `insuranceValidUntil` | the end date on the insurance certificate they sent you. It stops showing after that day |
| `googlePlaceId` | their Google place ID (search "Place ID Finder"). Adds a link to their Google reviews to the homeowner's email |

**No leads until both are on file.** A contractor gets no leads until
`registrationNumber`, `registrationCheckedOn` and `insuranceValidUntil` are all
filled in, and leads stop the day after the insurance ends. The upload script
lists who is missing what, and your copy of a lead names anyone skipped. If
nobody who fits has both, the lead comes only to you.

**First Sign reviews.** After the job, the homeowner opens **Profile → Your
quote requests** on the device they used and gives 1 to 5 stars. Only someone
whose request went to that contractor can rate them, once per property. Other
homeowners see the average and the number of reviews.

**You approve each review.** A review counts only after you open the link in
its email and press **Approve**. Search your inbox for the lead id to find the
homeowner's request, and call them if you're unsure. Reject a review only when
it's fake or not about a real job, never because the rating is low: hiding
honest bad reviews misleads homeowners and can break consumer protection rules.
A changed review needs approving again; until then the earlier one counts.

**Taking turns.** When several contractors match a request equally well (same
trades, and both by area or both without one), the one who has waited longest
gets it. A new contractor goes first. Fire leads have their own turns.

**Low scores.** Once 3 homeowners have rated a contractor and the average is
under 3, they get a lead only when nobody else matches. Your copy of the lead
says when that happened. The limits are `LOW_RATING` and `MIN_RATINGS` at the
top of the worker.

**Approved by mistake?** In the `first-sign-leads` KV namespace, delete the key
starting with `review:` that shows that lead id.

**Google rating in the app (optional).** Create a key in Google Cloud with
**Places API (New)** turned on, restrict it to that API, and save it on this
worker as the Secret `GOOGLE_PLACES_API_KEY`. Google needs billing turned on
and may charge past its free monthly amount. The rating is fetched live for
each request and never saved, because Google doesn't allow keeping it. Don't type Google ratings in by hand.

### Spam limits

One internet connection, and one email address, can send 5 requests a day
(`MAX_LEADS_PER_VISITOR`), and everyone together 30 (`MAX_LEADS_PER_DAY`). You
get an email when the day is full. The homeowner's confirmation repeats nothing
they typed except a first name, so it can't be used to send messages to
strangers.

This stops one person, not someone determined with many connections. If that
happens, add a Cloudflare Turnstile check to the form.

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
