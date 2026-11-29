import { site } from "@/lib/site";

/**
 * The way to get the app. Until fini has an App Store page (see `site.ts`)
 * this is a plain label, not a button: there is nothing to press yet.
 */
export function StoreButton({ size = "large" }: { size?: "large" | "small" }) {
  const large = size === "large";

  if (site.appStoreUrl) {
    return (
      <a
        href={site.appStoreUrl}
        className={
          large
            ? "inline-flex h-[66px] items-center rounded-[20px] bg-black px-8 text-[22px] font-bold text-white transition-transform duration-200 hover:scale-[1.03] active:scale-[0.98]"
            : "inline-flex h-11 items-center rounded-full bg-black px-5 text-base font-bold text-white transition-transform duration-200 hover:scale-[1.03] active:scale-[0.98]"
        }
      >
        Download for iOS
      </a>
    );
  }

  return (
    <p
      className={
        large
          ? "inline-flex h-[60px] items-center gap-3 rounded-full border border-black/10 bg-black/[0.03] px-7 text-[clamp(1rem,1.5vw,1.25rem)] font-semibold text-black/70"
          : "inline-flex h-11 items-center gap-2.5 rounded-full border border-black/10 bg-black/[0.03] px-4 text-[15px] font-semibold text-black/70"
      }
    >
      <span aria-hidden="true" className="pulse inline-block size-2.5 rounded-full bg-coral" />
      {large ? "Coming soon to the App Store" : "Coming soon"}
    </p>
  );
}
