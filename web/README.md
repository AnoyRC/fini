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
