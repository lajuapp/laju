'use client';

import { useState } from 'react';
import { Timer } from 'lucide-react';
import { useLanguage } from '@/context/LanguageContext';
import { Reveal } from './Reveal';

export function DisappearingMessagesSection() {
  const { t } = useLanguage();
  const [selectedTimer, setSelectedTimer] = useState<'5s' | '1h' | '24h'>('5s');

  const timers: Array<{ id: '5s' | '1h' | '24h'; label: string }> = [
    { id: '5s', label: t('disappear_preview_5s') },
    { id: '1h', label: t('disappear_preview_1h') },
    { id: '24h', label: t('disappear_preview_24h') },
  ];

  return (
    <section id="efemeral" className="bg-[#F5F4EF] px-4 py-14 sm:px-6 sm:py-20 lg:px-8 lg:py-24">
      <Reveal className="relative mx-auto min-h-[540px] max-w-7xl overflow-hidden rounded-[2rem] border border-white/50 bg-slate-950 shadow-[0_30px_80px_-42px_rgba(15,23,42,0.5)] sm:min-h-[580px] sm:rounded-[2.5rem] lg:min-h-[600px]">
        <img
          src="/images/disappearing-lake.jpg"
          alt="Ruang percakapan LAJU dengan pesan sementara di tepi danau senja"
          className="absolute inset-0 h-full w-full object-cover object-[68%_center]"
        />
        <div className="disappear-image-wash absolute inset-0" />

        <div className="relative z-10 mx-auto flex min-h-[540px] max-w-7xl flex-col justify-end gap-8 px-6 pb-9 pt-16 sm:min-h-[580px] sm:px-10 sm:pb-12 lg:min-h-[600px] lg:flex-row lg:items-center lg:justify-between lg:px-14 lg:py-16">
          <div className="max-w-xl space-y-4 text-left sm:space-y-5">
            <p className="font-mono text-[10px] font-bold uppercase tracking-[0.22em] text-[#D3E8D9] sm:text-xs">
              {t('story_ch05_num')} • {t('disappear_tag')}
            </p>
            <h2 className="text-3xl font-black leading-[1.08] tracking-tight text-white sm:text-4xl lg:text-5xl">
              {t('disappear_title_line1')}
              <br />
              <span className="text-[#B9DCC8]">{t('disappear_title_line2')}</span>
            </h2>
            <p className="max-w-lg text-sm leading-relaxed text-white/80 sm:text-base sm:leading-7">
              {t('disappear_desc')}
            </p>
          </div>

          {/* Interactive Ephemeral Timer Preview */}
          <div className="w-full max-w-sm rounded-3xl border border-white/15 bg-[#0B1015]/75 p-5 text-left text-white shadow-2xl backdrop-blur-md">
            <div className="flex items-center justify-between gap-2 pb-3 border-b border-white/10">
              <div className="flex items-center gap-2 text-xs font-bold text-[#B9DCC8]">
                <Timer className="h-4 w-4" />
                <span>{t('disappear_tag')}</span>
              </div>
              <span className="font-mono text-[11px] text-emerald-300">{selectedTimer}</span>
            </div>

            <div className="my-4 rounded-2xl bg-white/10 p-3.5 text-xs leading-relaxed text-white/95 sm:text-sm">
              {t('disappear_preview_msg')}
            </div>

            <div className="flex items-center gap-1.5" role="group" aria-label="Disappearing timer">
              {timers.map((item) => (
                <button
                  key={item.id}
                  type="button"
                  onClick={() => setSelectedTimer(item.id)}
                  className={`flex-1 min-h-[40px] rounded-xl px-2.5 py-1.5 font-mono text-[11px] font-semibold transition-all ${
                    selectedTimer === item.id
                      ? 'bg-[#B9DCC8] text-[#0D382C] shadow-sm'
                      : 'bg-white/10 text-white/80 hover:bg-white/20'
                  }`}
                >
                  {item.label}
                </button>
              ))}
            </div>
          </div>
        </div>
      </Reveal>
    </section>
  );
}
