'use client';

import { useEffect, useState } from 'react';

const CHAPTERS = [
  { id: 'manifesto', num: '01' },
  { id: 'cipher-proof', num: '02' },
  { id: 'fitur', num: '03' },
  { id: 'privasi', num: '04' },
  { id: 'efemeral', num: '05' },
  { id: 'mulai', num: '06' },
];

export function StoryProgressRail() {
  const [activeId, setActiveId] = useState<string>('manifesto');

  useEffect(() => {
    const observers: IntersectionObserver[] = [];

    CHAPTERS.forEach(({ id }) => {
      const el = document.getElementById(id);
      if (!el) return;

      const observer = new IntersectionObserver(
        (entries) => {
          entries.forEach((entry) => {
            if (entry.isIntersecting) {
              setActiveId(id);
            }
          });
        },
        { rootMargin: '-38% 0px -48% 0px', threshold: 0.01 }
      );

      observer.observe(el);
      observers.push(observer);
    });

    return () => {
      observers.forEach((obs) => obs.disconnect());
    };
  }, []);

  return (
    <aside
      aria-label="Chapter Navigation"
      className="fixed right-5 top-1/2 z-40 hidden -translate-y-1/2 flex-col items-center gap-2 rounded-full border border-[#DEDAD0]/80 bg-white/80 px-2 py-3 shadow-sm backdrop-blur-md xl:flex"
    >
      {CHAPTERS.map((ch) => {
        const isActive = activeId === ch.id;
        return (
          <a
            key={ch.id}
            href={`#${ch.id}`}
            aria-label={`Chapter ${ch.num}`}
            className={`flex h-7 w-7 items-center justify-center rounded-full font-mono text-[10px] font-bold transition-all duration-200 ${
              isActive
                ? 'bg-[#0D382C] text-white scale-105'
                : 'text-slate-400 hover:bg-[#EAE8DE] hover:text-slate-900'
            }`}
          >
            {ch.num}
          </a>
        );
      })}
    </aside>
  );
}
