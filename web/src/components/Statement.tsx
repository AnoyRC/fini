import type { CSSProperties } from "react";

/**
 * One of the large sentences that explain fini. Each word is its own
 * element so that, where the browser supports it, the sentence can darken
 * a word at a time as it scrolls into view (see `.statement` in globals.css).
 */
export function Statement({ children }: { children: string }) {
  const words = children.split(" ");
  const last = Math.max(words.length - 1, 1);

  return (
    <p className="statement mx-auto max-w-[1024px] text-center">
      {words.map((word, index) => (
        <span
          key={index}
          className="word"
          // How far through the sentence this word is, from 0 to 1.
          style={{ "--at": (index / last).toFixed(3) } as CSSProperties}
        >
          {word}
          {index < words.length - 1 ? " " : ""}
        </span>
      ))}
    </p>
  );
}
