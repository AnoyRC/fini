import type { CSSProperties, ReactNode } from "react";
import { Footer } from "./Footer";
import { Nav } from "./Nav";
import { StoreButton } from "./StoreButton";
import { legalUpdated, navLinks } from "@/lib/site";

/**
 * A page of plain reading, such as the privacy policy: the same bar, type
 * and footer as the home page, with the text set in one comfortable column.
 */
export function LegalPage({ title, summary, children }: { title: string; summary: string; children: ReactNode }) {
  return (
    <>
      <Nav links={navLinks()} action={<StoreButton size="small" />} home="/" />

      <main className="px-5 pt-[clamp(128px,16vw,200px)] pb-[clamp(88px,12vw,160px)] sm:px-8">
        <header className="mx-auto max-w-[760px]">
          <p className="rise text-[15px] font-semibold text-black/40 sm:text-base" style={{ "--order": 0 } as CSSProperties}>
            Last updated {legalUpdated}
          </p>
          <h1 className="legal-title rise mt-3" style={{ "--order": 1 } as CSSProperties}>
            {title}
          </h1>
          <p className="legal-summary rise mt-6" style={{ "--order": 2 } as CSSProperties}>
            {summary}
          </p>
        </header>

        <article className="legal mx-auto mt-[clamp(48px,7vw,88px)] max-w-[760px]">{children}</article>
      </main>

      <Footer />
    </>
  );
}
