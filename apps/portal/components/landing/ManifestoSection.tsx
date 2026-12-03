'use client';

import { useLanguage } from '@/context/LanguageContext';
import { Reveal } from './Reveal';

export function ManifestoSection() {
  const { t } = useLanguage();

  const stats = [
    { val: t('story_ch01_stat1_val'), lbl: t('story_ch01_stat1_lbl') },
    { val: t('story_ch01_stat2_val'), lbl: t('story_ch01_stat2_lbl') },
    { val: t('story_ch01_stat3_val'), lbl: t('story_ch01_stat3_lbl') },
  ];

  return (
    <section
      id="manifesto"
      aria-labelledby="manifesto-heading"
      className="relative border-t border-[#EAE8DE] bg-[#F5F4EF] py-24 sm:py-32 lg:py-36"
    >
      <div className="mx-auto max-w-7xl px-5 sm:px-8 lg:px-8">
        <Reveal className="max-w-5xl space-y-10 text-left">
          <p className="font-mono text-[11px] font-bold uppercase tracking-[0.22em] text-[#0D382C]">
            {t('story_ch01_num')}
          </p>
          <h2
            id="manifesto-heading"
            className="text-[1.95rem] font-black leading-[1.35] tracking-[-0.025em] text-slate-950 sm:text-4xl sm:leading-[1.3] lg:text-[3.25rem] lg:leading-[1.28]"
          >
            {t('story_ch01_lead')}
          </h2>
        </Reveal>

        <div className="mt-16 grid grid-cols-1 border-t border-[#DEDAD0] sm:mt-20 sm:grid-cols-3">
          {stats.map((item, idx) => (
            <Reveal
              key={item.lbl}
              delay={idx * 90}
              className="border-b border-[#DEDAD0] py-7 text-left sm:border-b-0 sm:border-r sm:px-8 sm:py-9 sm:first:pl-0 sm:last:border-r-0"
            >
              <div className="font-mono text-4xl font-black tracking-tight text-[#0D382C] sm:text-5xl">
                {item.val}
              </div>
              <div className="mt-2 text-xs font-semibold uppercase tracking-[0.12em] text-slate-600 sm:text-sm sm:normal-case sm:tracking-normal">
                {item.lbl}
              </div>
            </Reveal>
          ))}
        </div>
      </div>
    </section>
  );
}
