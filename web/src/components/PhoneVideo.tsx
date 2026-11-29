"use client";

import { useEffect, useRef } from "react";

/**
 * A silent recording of the app, playing on the phone's screen. It plays
 * only while it is on screen, and not at all for people who have asked
 * their device for less motion; they see the still Home screen instead.
 */
export function PhoneVideo() {
  const ref = useRef<HTMLVideoElement>(null);

  useEffect(() => {
    const video = ref.current;
    if (!video) return;
    const lessMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

    const observer = new IntersectionObserver(
      ([entry]) => {
        if (entry.isIntersecting && !lessMotion.matches) {
          // A browser may refuse to start playback; the poster stays up if so.
          video.play().catch(() => undefined);
        } else {
          video.pause();
        }
      },
      { threshold: 0.2 },
    );
    observer.observe(video);
    return () => observer.disconnect();
  }, []);

  return (
    <video
      ref={ref}
      className="block size-full object-cover"
      muted
      loop
      playsInline
      preload="metadata"
      poster="/app-loop-poster.jpg"
      aria-label="fini in use: the Home screen, logging a spend, the month in plain words, a trip and a card."
    >
      <source src="/app-loop.mp4" type="video/mp4" />
    </video>
  );
}
