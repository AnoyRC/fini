"use client";

import { useEffect, useState, type ReactNode } from "react";
import type { FooterLink } from "@/lib/site";
import { Wordmark } from "./Glyphs";

/**
 * The bar that floats at the top once the opening screen has scrolled away.
 * On the opening screen itself it stays out of the way, since the same
 * name and action are already in view there.
 *
 * On a page with no opening screen (the privacy policy, the terms), pass
 * `home`: the bar is always there, and the name leads back to the home page.
 */
export function Nav({ links, action, home }: { links: FooterLink[]; action: ReactNode; home?: string }) {
  const [shown, setShown] = useState(home !== undefined);

  useEffect(() => {
    if (home !== undefined) return;
    const hero = document.querySelector("[data-hero]");
    if (!hero) return;
    // Shown once less than about two thirds of the opening screen is left.
    const observer = new IntersectionObserver(([entry]) => setShown(entry.intersectionRatio < 0.65), {
      threshold: [0, 0.65, 1],
    });
    observer.observe(hero);
    return () => observer.disconnect();
  }, [home]);

  return (
    <header
      inert={!shown}
      className={`fixed inset-x-3 top-3 z-50 transition-[transform,opacity] duration-500 ease-[cubic-bezier(0.2,0.7,0.2,1)] sm:inset-x-6 sm:top-5 ${
        shown ? "translate-y-0 opacity-100" : "pointer-events-none -translate-y-[140%] opacity-0"
      }`}
    >
      <nav
        aria-label="Site"
        className="mx-auto flex h-14 max-w-[1437px] items-center justify-between rounded-full border border-black/[0.06] bg-white/80 pr-1.5 pl-6 backdrop-blur-[20px] sm:h-[72px] sm:pr-3.5 sm:pl-9"
      >
        <a
          href={home ?? "#top"}
          aria-label={home !== undefined ? "fini, home" : "fini, back to the top"}
          className="text-[22px] sm:text-[26px]"
        >
          <Wordmark />
        </a>
        <div className="flex items-center gap-7">
          {links.map((link) => (
            <a
              key={link.label}
              href={link.href}
              className="hidden text-lg font-bold tracking-[-0.01em] transition-opacity hover:opacity-60 sm:block"
            >
              {link.label}
            </a>
          ))}
          {action}
        </div>
      </nav>
    </header>
  );
}
