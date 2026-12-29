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

### Updating the site later

Build again (step 2), then upload the whole new `build\web` folder to the
**same** project, so the address stays the same.

- **Address ends in `.workers.dev`** (made with "Upload your static files"):
  open **Workers & Pages**, open the site's Worker, and use **Create
  deployment** (top right, or on its **Deployments** tab) to drag in the folder.
- **Address ends in `.pages.dev`:** open the project, choose **Create
  deployment** and drag in the folder.

If a Worker shows only **Edit code** and no way to upload a folder, stop there.
Don't edit the code. Uploading it as a new project works, but gives the site a
new address.

## 4. Test it on a phone

1. Open the address, run a Quick Scan and check that the report says "Checked
   by Gemini AI photo review".
2. Send one quote with your own details and check the email arrives.

## Before you share it widely

- **Google's free tier** may use the photos to improve its products, and has a
  daily limit. When the limit is reached, scans stop with "try again". Turning
  on billing for the key fixes both. Set a budget alert in Google first.
- **The review server's address is public.** It only accepts First Sign photo
  checks, 30 a day per internet connection. Someone with many connections could
  still use up your limit, so watch its request count in Cloudflare.
- **`ALLOWED_ORIGIN`** on both workers can be set to the site's address so
  other websites can't call them. It takes one address, so the app run from
  your own computer in Edge stops working with them while it is set.
- Reports are saved in each visitor's browser only.

## If a phone shows a garbled screen

Torn shapes or stretched text usually come from the phone's graphics chip, not
from the app. To check, open the site with `/?draw=cpu` added to its address.
That draws everything without the chip, so it is slower. If the screen is clean
that way, the chip is the cause; note the phone model and Chrome version.
