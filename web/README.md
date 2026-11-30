# fini website

The landing page for fini: one page, built with Next.js (App Router) and
Tailwind CSS.

```bash
npm install
npm run dev      # http://localhost:3000
npm run build    # production build
npm run lint
```

## Before it goes live

Everything that depends on where fini is published is in
[`src/lib/site.ts`](src/lib/site.ts). A link whose value is empty is left off
the page.

| Setting | What it does | Now |
|---|---|---|
| `appStoreUrl` | Turns the "Coming soon" label into a "Download for iOS" button | empty |
| `contactEmail` | Adds "Contact" to the footer and the top bar | empty |
| `xUrl` | Adds "X" to the footer and the top bar | empty |
| `NEXT_PUBLIC_SITE_URL` (environment) | The site's own address, needed for link previews | not set |

## Deploy with PM2

The site runs as one PM2 process, `fini-web`, on `127.0.0.1:7081`
([ecosystem.config.cjs](ecosystem.config.cjs)), next to the API's `fini-api`
on 7080 (see `server/README.md`). A reverse proxy serves the site's domain and
passes requests to it.

### First time on the host

Needs Node 20.9 or newer, git and PM2 (`npm install -g pm2`), the same as the
server.

1. In `web/`, write `.env.production.local` with the site's own address. It is
   built into the pages, so it must be there **before** building:

   ```bash
   echo 'NEXT_PUBLIC_SITE_URL=https://<the site>' > .env.production.local
   ```

2. Fill in `src/lib/site.ts` (see "Before it goes live") and commit it, so the
   host builds the same page.

3. Build and start:

   ```bash
   npm ci && npm run build && pm2 start ecosystem.config.cjs
   ```

4. Check it:

   ```bash
   curl -sI http://127.0.0.1:7081/ | head -1
   ```

   It should answer `HTTP/1.1 200 OK`. Also try `/privacy` and `/terms`.

5. If not done already for the API: `pm2 save`, then `pm2 startup` and the
   one command it prints, and `pm2 install pm2-logrotate`.

### The reverse proxy

With nginx, in the `server { … }` block for the site's domain (with HTTPS):

```nginx
location / {
    proxy_pass http://127.0.0.1:7081;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

### Each update

```bash
cd fini && git pull && cd web
```

```bash
npm ci && npm run build && pm2 reload fini-web
```

### After the site is live

Put its address in `FINI_WEBSITE_URL` in `main-app/project.yml`, so the app
links the privacy policy and terms.

## What's where

- `src/app/page.tsx`: the page, top to bottom.
- `src/app/globals.css`: type sizes, the phone, and all motion.
- `src/components/`: the floating bar, the phone's video, the headline's
  small pictures, and the large sentences.
- `public/app-loop.mp4`: a silent recording of the app with sample data,
  shown on the phone. `app-loop-poster.jpg` is its first frame.
- `src/app/icon.png`, `apple-icon.png`, `opengraph-image.png`: the browser
  icon and the image shown when the page is shared.

## Notes

- The page is light only, by design.
- The large sentences darken a word at a time as they scroll into view, in
  browsers that support scroll-driven animation. Elsewhere, and for anyone
  who has asked for less motion, they are simply shown.
- The video plays only while it is on screen, and not at all with reduced
  motion.
- Next.js in this project is newer than most examples online. `AGENTS.md`
  points to the guides bundled with it in `node_modules/next/dist/docs/`.
