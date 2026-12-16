# AI photo review setup

First Sign can send a scan's photos to Claude, Anthropic's AI model, which looks at each photo and reports what it sees. This replaces the on-device check, which reads pixel statistics and photo labels and often gets the finding wrong.

Nothing is turned on until you configure it. No key is stored in the code.

## What it costs

You pay Anthropic per scan, based on how much the model reads and writes. With the default model (`claude-opus-5-5`, $4 per million input tokens and $20 per million output tokens), a typical 6-photo scan reads about 15,000 tokens of images and writes a few thousand tokens, which comes to roughly 10 to 20 cents. A one-photo Quick Scan costs a few cents. Check current prices at https://www.anthropic.com/pricing before you launch.

To spend less, set `AI_PHOTO_REVIEW_MODEL` to a smaller model such as `claude-sonnet-5-5`. Test it on your own photos first, because a smaller model may miss more.

## 1. Get an API key

1. Create an account in the Claude Console at https://platform.claude.com.
2. Add a payment method and, if you like, a monthly spend limit.
3. Create an API key under **API keys**. It starts with `sk-ant-`.

Keep the key private. Anyone who has it can spend money on your account.

## 2. Try it on your own device

Paste the key into your local `formspree.env.json` (it is gitignored, so it is not committed):

```json
"ANTHROPIC_API_KEY": "sk-ant-..."
```

Then run as usual:

```powershell
flutter run -d windows --dart-define-from-file=formspree.env.json
```

The loading screen says "AI is reviewing your photos" and the report's source line says "AI photo review · Claude".

## 3. Before you publish: use a review server

A key built into an app can be pulled out of the installed app by anyone who downloads it. For a store release, put the key on a small server you control and point the app at it instead:

```json
"ANTHROPIC_API_KEY": "",
"AI_PHOTO_REVIEW_URL": "https://your-server.example/review"
```

When `AI_PHOTO_REVIEW_URL` is set, the app sends the same request body to that address and sends no key. The server only has to add three headers and pass the request on to `https://api.anthropic.com/v1/messages`:

```
x-api-key: <your key, kept on the server>
anthropic-version: 2026-10-21
anthropic-beta: server-side-fallback-2026-07-01
```

and return the response unchanged. Any small serverless function works (for example a Cloudflare Worker, Vercel or Firebase function). It is a good place to add a per-user or per-day limit so nobody can run up your bill.

## How it fits the app

- The model must pick each finding's title from the list the app already understands, so contractor routing, retake tips and the house map keep working.
- It is told that a photo's label ("Roof & eaves") is not evidence of damage, to report only what it can see, and to ask for a closer photo instead of guessing.
- If the review fails for any reason (no internet, an error, a declined request), the scan falls back to Google Cloud Vision if configured, then to the on-device check, so the app never stops working.

## Settings

| Name | What it does |
| --- | --- |
| `ANTHROPIC_API_KEY` | Calls Claude directly from the app. For testing only. |
| `AI_PHOTO_REVIEW_URL` | Your review server. Used instead of the key when set. |
| `AI_PHOTO_REVIEW_MODEL` | Optional. Defaults to `claude-opus-5-5`. |

The code is in `lib/services/ai_photo_review_service.dart`, and its tests are in `test/ai_photo_review_service_test.dart`.
