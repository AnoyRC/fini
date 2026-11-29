// The small pictures set into the headline, and fini's wordmark.
// They are decoration: the words beside them carry the meaning.

/** A banknote. */
export function NoteGlyph() {
  return (
    <svg className="glyph" viewBox="0 0 136 96" aria-hidden="true" focusable="false">
      <rect width="136" height="96" rx="24" fill="currentColor" />
      <circle cx="68" cy="48" r="19" fill="#fff" />
      <circle cx="27" cy="48" r="6.5" fill="#fff" />
      <circle cx="109" cy="48" r="6.5" fill="#fff" />
    </svg>
  );
}

/** Two arrows chasing each other: something that repeats by itself. */
export function LoopGlyph() {
  return (
    <svg className="glyph" viewBox="5 5 90 90" aria-hidden="true" focusable="false">
      <g fill="none" stroke="currentColor" strokeWidth="13" strokeLinecap="round">
        <path d="M19 41 A32 32 0 0 1 74 28" />
        <path d="M81 59 A32 32 0 0 1 26 72" />
      </g>
      <g fill="currentColor" stroke="currentColor" strokeWidth="6" strokeLinejoin="round">
        <path d="M86 12 L88 41 L62 34 Z" />
        <path d="M14 88 L12 59 L38 66 Z" />
      </g>
    </svg>
  );
}

/** fini's dot, as it sits beside today's date in the app. */
export function DotGlyph() {
  return (
    <span
      aria-hidden="true"
      className="mr-[0.2em] ml-[0.02em] inline-block size-[0.48em] rounded-full bg-coral align-[0.05em]"
    />
  );
}

/** The name with its dot. Sized by the text around it. */
export function Wordmark({ className = "" }: { className?: string }) {
  return (
    <span className={`inline-flex items-center font-extrabold tracking-[-0.03em] ${className}`}>
      fini
      <span aria-hidden="true" className="ml-[0.16em] mt-[0.12em] inline-block size-[0.34em] rounded-full bg-coral" />
    </span>
  );
}
