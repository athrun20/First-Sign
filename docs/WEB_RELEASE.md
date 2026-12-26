# Put First Sign online

First Sign runs as a website on Cloudflare Pages, next to the lead server and
the photo review server. The free address looks like
`https://first-sign.pages.dev`.

**Never put a key in the website.** Anyone can read a public site's files. The
Gemini key stays in the `first-sign-review` worker as a secret, and the site
only knows that worker's address. `scripts\build_web_release.ps1` leaves every
key out and searches the finished files to make sure.

## 1. Check the review server

1. In Cloudflare, open **Workers & Pages → first-sign-review → Settings →
   Variables and Secrets**. `GEMINI_API_KEY` must be listed as a **Secret**.
   If the worker or the secret isn't there, follow "Set up the Gemini review
   server" in [AI_PHOTO_REVIEW_SETUP.md](AI_PHOTO_REVIEW_SETUP.md).
2. In `formspree.env.json`, set `AI_PHOTO_REVIEW_URL` to the worker's address
   with `/review` at the end.

## 2. Build the website

```powershell
git checkout main
git pull
.\scripts\build_web_release.ps1
```

The script checks both servers first, without sending a photo or a quote. It
stops and says why if something isn't ready.

## 3. Upload it

1. In Cloudflare, open **Workers & Pages → Create application**, and choose
   the **Pages** option to drag and drop your files (also called direct
   upload). Cloudflare moves these buttons around; pick the closest match.
2. Name the project `first-sign`. If that's taken, the address gets a slightly
   different name.
3. Drag in the `build\web` folder and press **Deploy site**.

To update the site later, build again, open the `first-sign` project, choose
**Create deployment** and drag in the new folder.

## 4. Test it on a phone

1. Open the address, run a Quick Scan and check that the report says "Checked
   by Gemini AI photo review".
2. Send one quote with your own details and check the email arrives.

## Before you share it widely

- **Google's free tier** may use the photos to improve its products, and has a
  daily limit. When the limit is reached, scans stop with "try again". Turning
  on billing for the key fixes both. Set a budget alert in Google first.
- **The review server's address is public.** It only accepts First Sign photo
  checks, but someone could copy one and use up your limit. Watch its request
  count in Cloudflare.
- **`ALLOWED_ORIGIN`** on both workers can be set to the site's address so
  other websites can't call them. It takes one address, so the app run from
  your own computer in Edge stops working with them while it is set.
- Reports are saved in each visitor's browser only.
