# AI photo review setup

First Sign can send a scan's photos to an AI model that looks at each photo and reports what it sees. This replaces the on-device check, which reads pixel statistics and photo labels and often gets the finding wrong.

Two services are supported. Nothing is turned on until you configure one, and no key is stored in the code.

| | Gemini free tier (Google) | Claude (Anthropic) |
| --- | --- | --- |
| Cost | Free, within Google's daily limits | About 10 to 20 cents per 6-photo scan |
| Card needed | No | Yes |
| Your customers' photos | Google may use them to improve its products, and its staff may read them | Not used for training |
| Customers in Europe, the UK or Switzerland | Not allowed on the free tier | Allowed |
| Default model | `gemini-3.6-flash` | `claude-opus-5-5` |

A good path: start on the Gemini free tier while you test and have a handful of users, then move to a paid service (Gemini's paid tier or Claude) before you have many customers, so their home photos stay private. Switching is a settings change, not a code change.

## Option A: Gemini free tier

### Get a free key

1. Sign in at Google AI Studio, https://aistudio.google.com, with a Google account. You must be 18 or older.
2. Choose **Get API key**, then **Create API key**. It starts with `AIza`.
3. You don't need to add billing to use the free tier. Your daily limit is shown in AI Studio under rate limits. Google doesn't publish a fixed number; other developers report around 1,500 requests a day for Flash models. Each scan is one request, or two when it finds fire or, on a multi-photo scan, serious damage.

### What the free tier means for your customers

Google's terms for the free tier (https://ai.google.dev/gemini-api/terms) say:

- Google uses what you send to improve its products and AI.
- People at Google may read and label the photos, after they're separated from your account.
- You shouldn't send sensitive, confidential or personal information.
- You may not use the free tier for an app that serves people in the European Economic Area, Switzerland or the UK.

Home photos can show a house number, a car's license plate or people. Tell customers in your privacy policy that photos are sent to Google for review, and ask them to keep people and house numbers out of frame. Turning on billing for the same Google key moves you to the paid tier, where Google doesn't use the data this way. The app's own Privacy & data screen, its welcome sheet and its quote screens change their wording by themselves when a Gemini or Claude key (or a review server) is set, saying where photos go. If you move to Gemini's paid tier, update the free-tier sentence in `lib/legal/privacy_copy.dart`, and keep any privacy policy you publish elsewhere in step.

### Try it

Paste the key into your local `formspree.env.json` (it is gitignored, so it is not committed):

```json
"GEMINI_API_KEY": "AIza..."
```

Then run as usual:

```powershell
flutter run -d windows --dart-define-from-file=formspree.env.json
```

The loading screen says "AI is reviewing your photos" and the report's source line says "AI photo review · Gemini".

## Option B: Claude

You pay Anthropic per scan. With the default model (`claude-opus-5-5`, $4 per million input tokens and $20 per million output tokens), a typical 6-photo scan comes to roughly 10 to 20 cents, and a one-photo Quick Scan a few cents. Check current prices at https://www.anthropic.com/pricing.

1. Create an account in the Claude Console at https://platform.claude.com.
2. Add a payment method and, if you like, a monthly spend limit.
3. Create an API key under **API keys**. It starts with `sk-ant-`.
4. Paste it into `formspree.env.json` as `"ANTHROPIC_API_KEY": "sk-ant-..."` and run as above.

If both keys are set, Claude is used unless you set `"AI_PHOTO_REVIEW_PROVIDER": "gemini"`.

## Before you publish: use a review server

A key built into an app can be pulled out of the installed app by anyone who downloads it, and they could then use up your free quota or spend money on your account. Before you release the app, put the key on a small server you control and point the app at it instead.

This repo includes one: `server/gemini-review-worker.js`, for Cloudflare Workers. Cloudflare's free plan allows 100,000 requests a day, and each scan is one or two requests. Everything below happens in a web browser; no command line is needed.

### Set up the Gemini review server

1. Make a free account at https://dash.cloudflare.com/sign-up.
2. In the dashboard, open **Workers & Pages** and choose **Create**. Pick the **Hello World** starter, name it `first-sign-review`, and press **Deploy**. (Cloudflare sometimes renames buttons; look for the closest match.)
3. Press **Edit code**. Delete everything in the editor, paste in the whole of `server/gemini-review-worker.js` from this repo, and press **Deploy**.
4. Go back to the worker, open **Settings**, then **Variables and Secrets**, and press **Add**. Choose the type **Secret**, name it `GEMINI_API_KEY`, paste your Gemini key as the value, and save (press **Deploy** if asked). The key now lives only on Cloudflare.
5. Copy the worker's address from its overview page. It looks like `https://first-sign-review.<your-name>.workers.dev`.
6. In your local `formspree.env.json`, set these lines (add `/review` to the end of the address):

```json
"GEMINI_API_KEY": "",
"AI_PHOTO_REVIEW_URL": "https://first-sign-review.<your-name>.workers.dev/review",
"AI_PHOTO_REVIEW_PROVIDER": "gemini"
```

7. Turn on the daily limit per visitor. In Cloudflare, open **Storage & Databases → KV** and create a namespace called `first-sign-limits`. Then open the worker's **Settings → Bindings → Add → KV namespace**, type `LIMITS` as the variable name, pick `first-sign-limits`, and save. Open the worker's address (without `/review`) in a browser: it should show `"visitor_limit_saved":true`.
8. Stop the app and run it again with `--dart-define-from-file=formspree.env.json`. A report should show the green "Checked by Gemini AI photo review" line. If it shows the red note instead, the reason in the note comes from the server or from Google.

`AI_PHOTO_REVIEW_PROVIDER` must be `gemini`: with no key in the app, the app can't tell which service the server talks to.

### What the server does

- It accepts only POST requests to `/review` whose body starts with First Sign's instructions and ends with its answer format, up to 20 MB. Anything else gets an error and never reaches Google.
- It adds your key and sends the request to Gemini (`gemini-3.6-flash` unless you set a `GEMINI_MODEL` text variable), trying the next Flash model if Google says a model is gone, and returns Google's answer unchanged.
- One internet connection can make 30 photo checks a day (a scan uses one or two). Change it with a text variable `MAX_CHECKS_PER_VISITOR`. Checks that fail don't count.
- The worker's address is public. The limit stops one person, not someone with many connections, so set a budget alert in Google before you turn on billing, and watch the request count on the worker's overview page.
- For a web version of the app, you can add a text variable `ALLOWED_ORIGIN` set to your site's address (for example `https://firstsign.example`) so other websites can't call it from a browser. Phone and desktop apps aren't affected.

To test changes to the server code: `node --test server/gemini-review-worker.test.mjs`.

### Claude through a server

The included server is for Gemini. For Claude, a server does the same job: it adds the headers `x-api-key: <your key>`, `anthropic-version: 2026-10-21` and `anthropic-beta: server-side-fallback-2026-07-01`, POSTs the app's body unchanged to `https://api.anthropic.com/v1/messages`, and returns the response unchanged. Set `AI_PHOTO_REVIEW_PROVIDER` to `claude`.

## How it fits the app

- The model must pick each finding's title from the list the app already understands, so contractor routing, retake tips and the house map keep working.
- It is told that a photo's label ("Roof & eaves") is not evidence of damage, to report only what it can see, and to ask for a closer photo instead of guessing.
- If the review fails for any reason (no internet, a daily limit reached, an error, a declined request), the scan falls back to Google Cloud Vision if configured, then to the on-device check, so the app never stops working.
- When that happens, the report shows a red note saying the AI check couldn't run and why (for example, the key wasn't accepted, the daily limit was reached, or the model wasn't found). The older check's findings are capped at 70% confidence ("Moderate Confidence") on those reports, because it often reports damage on healthy roofs.
- The loading screen saying "AI is reviewing your photo" only means a key or review server is set. Check the report for the red note to know whether the AI actually answered.

## Settings

| Name | What it does |
| --- | --- |
| `GEMINI_API_KEY` | Calls Gemini directly from the app. For testing only. |
| `ANTHROPIC_API_KEY` | Calls Claude directly from the app. For testing only. |
| `AI_PHOTO_REVIEW_PROVIDER` | Optional: `gemini` or `claude`. Needed with a review server; otherwise picked from the key you set. |
| `AI_PHOTO_REVIEW_URL` | Your review server. Used instead of a key when set. |
| `AI_PHOTO_REVIEW_MODEL` | Optional. Defaults to `gemini-3.6-flash` or `claude-opus-5-5`. If Google says a Gemini model isn't found, the app tries `gemini-3.6-flash`, `gemini-3.8-flash` and `gemini-3.5-flash` in turn. |

The code is in `lib/services/ai_photo_review_service.dart`, and its tests are in `test/ai_photo_review_service_test.dart`.
