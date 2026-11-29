import { footerLinks } from "@/lib/site";
import { Wordmark } from "./Glyphs";

/** The foot of every page: the name, the links that exist, and the year. */
export function Footer() {
  const links = footerLinks();

  return (
    <footer className="flex flex-col items-center gap-2 px-5 pb-[clamp(56px,8vw,110px)] text-center font-bold text-black/30">
      <p className="text-[22px] text-black/15">
        <Wordmark />
      </p>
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
      <p className="text-sm font-semibold sm:text-base">A budget planner for iPhone, iPad and Mac</p>
      <p className="text-sm font-semibold">&copy; 2026 fini</p>
    </footer>
  );
}
