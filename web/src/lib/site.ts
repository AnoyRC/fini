/**
 * Everything on the page that depends on where fini is published.
 * A link whose value is empty is left off the page, so nothing here points
 * at an address that doesn't exist yet.
 */
export const site = {
  name: "fini",
  title: "fini: the budget planner that runs itself",
  description:
    "Tell fini what's in your bank, what you earn and what you owe each month. After that, just log what you spend, and it keeps track of what's left.",

  /**
   * The address this site is served from, such as "https://example.com".
   * Set NEXT_PUBLIC_SITE_URL when building; link previews need it to find
   * the preview image.
   */
  url: process.env.NEXT_PUBLIC_SITE_URL ?? "",

  /**
   * fini's App Store page. While this is empty the page says "Coming soon"
   * where the download button will go.
   */
  appStoreUrl: "",

  /** An address people can write to. Shown as "Contact" in the footer. */
  contactEmail: "",

  /** fini's profile on X. */
  xUrl: "",
} as const;

export type FooterLink = { label: string; href: string };

/** The day the privacy policy and terms last changed. Shown on both pages. */
export const legalUpdated = "29 November 2026";

/** The links in the floating bar: only the ones that have somewhere to go. */
export function navLinks(): FooterLink[] {
  const links: FooterLink[] = [];
  if (site.appStoreUrl) links.push({ label: "App Store", href: site.appStoreUrl });
  if (site.contactEmail) links.push({ label: "Contact", href: `mailto:${site.contactEmail}` });
  if (site.xUrl) links.push({ label: "X", href: site.xUrl });
  return links;
}

/** The footer's links: the same, plus the privacy policy and terms. */
export function footerLinks(): FooterLink[] {
  return [...navLinks(), { label: "Privacy", href: "/privacy" }, { label: "Terms", href: "/terms" }];
}
