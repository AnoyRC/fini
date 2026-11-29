import type { CSSProperties } from "react";
import { DotGlyph, LoopGlyph, NoteGlyph, Wordmark } from "@/components/Glyphs";
import { Nav } from "@/components/Nav";
import { PhoneVideo } from "@/components/PhoneVideo";
import { Statement } from "@/components/Statement";
import { StoreButton } from "@/components/StoreButton";
import { footerLinks } from "@/lib/site";

/** The order in which the opening screen's pieces arrive. */
const order = (n: number) => ({ "--order": n }) as CSSProperties;

export default function Home() {
  const links = footerLinks();

  return (
    <>
      <Nav links={links} action={<StoreButton size="small" />} />

      <main id="top">
        {/* Opening screen */}
        <section
          data-hero
          className="flex min-h-svh flex-col items-center justify-center px-5 pt-20 pb-14 text-center sm:px-8"
        >
          <p className="rise text-[clamp(1.375rem,2vw,1.6875rem)]" style={order(0)}>
            <Wordmark />
          </p>

          <h1 className="display rise mt-[0.3em]" style={order(1)}>
            <span className="md:block">
              The <NoteGlyph />
              budget planner
            </span>{" "}
            <span className="md:block">
              that <LoopGlyph />
              runs itself, so
            </span>{" "}
            <span className="md:block">
              you know <DotGlyph />
              what&rsquo;s left
            </span>
          </h1>

          <div className="rise mt-[clamp(2.25rem,4.5vw,3.75rem)]" style={order(2)}>
            <StoreButton />
          </div>

          {/* One line with dots between on a wide screen; a short stack on a phone. */}
          <ul
            className="rise mt-[clamp(2rem,4vw,3.5rem)] flex flex-col items-center gap-x-7 gap-y-1 text-[clamp(0.9375rem,1.4vw,1.25rem)] font-semibold text-black/30 sm:flex-row"
            style={order(3)}
          >
            <li>Works offline</li>
            <li aria-hidden="true" className="hidden sm:block">
              &bull;
            </li>
            <li>No account needed</li>
            <li aria-hidden="true" className="hidden sm:block">
              &bull;
            </li>
            <li>iPhone, iPad and Mac</li>
          </ul>
        </section>

        {/* The app itself */}
        <section aria-label="fini in use" className="px-3 sm:px-[5vw]">
          <div className="mx-auto flex max-w-[1362px] justify-center overflow-clip rounded-[clamp(32px,4.2vw,60px)] bg-black/[0.02] py-[clamp(56px,9vw,128px)]">
            <div className="phone">
              <div className="phone-screen">
                <PhoneVideo />
              </div>
            </div>
          </div>
        </section>

        {/* What it does, in three sentences */}
        <section className="space-y-[clamp(56px,8vw,112px)] px-5 py-[clamp(88px,13vw,190px)] sm:px-8">
          <h2 className="sr-only">What fini does</h2>
          <Statement>
            fini starts from what&rsquo;s in your bank, adds what you earn and takes off what you owe. What&rsquo;s
            left is the number you see.
          </Statement>
          <Statement>
            Salary, rent and subscriptions log themselves on their day. You only add what you spend.
          </Statement>
          <Statement>
            Split bills with friends, keep card due dates in view and track trips, forex included. It all stays on
            your device, with no account needed.
          </Statement>
        </section>

        <section className="flex flex-col items-center px-5 pb-[clamp(72px,9vw,120px)] text-center">
          <StoreButton />
          <p className="mt-6 max-w-md text-[15px] font-medium text-black/40 sm:text-base">
            fini Pro, with backup and sync across your devices, is on its way.
          </p>
        </section>
      </main>

      <footer className="flex flex-col items-center gap-2 px-5 pb-[clamp(56px,8vw,110px)] text-center font-bold text-black/30">
        <p className="text-[22px] text-black/15">
          <Wordmark />
        </p>
        {links.length > 0 && (
          <ul className="flex flex-wrap items-center justify-center gap-x-2.5 gap-y-1 text-lg sm:text-xl">
            {links.map((link, index) => (
              <li key={link.label} className="flex items-center gap-2.5">
                {index > 0 && <span aria-hidden="true">&bull;</span>}
                <a href={link.href} className="transition-colors hover:text-black">
                  {link.label}
                </a>
              </li>
            ))}
          </ul>
        )}
        <p className="text-sm font-semibold sm:text-base">A budget planner for iPhone, iPad and Mac</p>
        <p className="text-sm font-semibold">&copy; 2026 fini</p>
      </footer>
    </>
  );
}
