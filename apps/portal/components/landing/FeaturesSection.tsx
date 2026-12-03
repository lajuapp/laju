'use client';

import {
  MessageSquare,
  PhoneCall,
  Clock,
  Radio,
  ShieldCheck,
  EyeOff,
} from 'lucide-react';
import { useLanguage } from '@/context/LanguageContext';
import { Reveal } from './Reveal';

export function FeaturesSection() {
  const { t } = useLanguage();

  const featureItems = [
    { icon: MessageSquare, title: t('features_item1_title'), desc: t('features_item1_desc') },
    { icon: PhoneCall, title: t('features_item2_title'), desc: t('features_item2_desc') },
    { icon: Clock, title: t('features_item3_title'), desc: t('features_item3_desc') },
    { icon: Radio, title: t('features_item4_title'), desc: t('features_item4_desc') },
    { icon: ShieldCheck, title: t('features_item5_title'), desc: t('features_item5_desc') },
    { icon: EyeOff, title: t('features_item6_title'), desc: t('features_item6_desc') },
  ];

  return (
    <section
      id="fitur"
      className="relative overflow-x-clip border-t border-[#EAE8DE] bg-[#F5F4EF] py-20 sm:py-24 lg:py-28"
    >
      <div className="mx-auto max-w-7xl px-5 sm:px-8 lg:px-8">
        <div className="grid grid-cols-1 items-start gap-12 lg:grid-cols-12 lg:gap-14">
          {/* Left Sticky Editorial Column */}
          <div className="space-y-7 text-left lg:sticky lg:top-28 lg:col-span-5">
            <Reveal className="space-y-3 sm:space-y-4">
              <p className="font-mono text-[10px] font-bold uppercase tracking-[0.22em] text-[#0D382C] sm:text-xs">
                {t('story_ch03_num')} • {t('features_tag')}
              </p>
              <h2 className="text-3xl font-black leading-[1.06] tracking-tight text-slate-900 sm:text-4xl lg:text-[2.85rem]">
                {t('features_title_line1')}
                <br />
                <span className="text-[#0D382C]">{t('features_title_line2')}</span>{' '}
                {t('features_title_line3')}
              </h2>
              <p className="max-w-xl text-sm leading-relaxed text-slate-600 sm:text-base sm:leading-7">
                {t('features_subtitle')}
              </p>
            </Reveal>

            <Reveal direction="left" delay={80}>
              <div className="landing-image-frame group relative aspect-[16/11] overflow-hidden rounded-[1.75rem] border border-stone-200/80 bg-white shadow-[0_22px_55px_-35px_rgba(15,23,42,0.45)] sm:rounded-[2rem] lg:aspect-[5/4]">
                <img
                  src="/images/features-dual-phones.jpg"
                  alt="LAJU Antarmuka Obrolan dan Pengaturan Privasi"
                  className="h-full w-full object-cover transition-transform duration-700 ease-out group-hover:scale-[1.025]"
                />
                <div className="pointer-events-none absolute inset-x-0 bottom-0 h-20 bg-gradient-to-t from-slate-950/15 to-transparent" />
              </div>
            </Reveal>
          </div>

          {/* Right Narrative Feature List */}
          <div className="divide-y divide-[#DEDAD0] border-y border-[#DEDAD0] lg:col-span-7">
            {featureItems.map(({ icon: Icon, title, desc }, idx) => (
              <Reveal
                key={title}
                delay={idx * 55}
                className="group py-7 transition-colors duration-200 hover:bg-white/45 sm:px-4 sm:py-8"
              >
                <div className="flex items-start gap-4 sm:gap-5">
                  <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-2xl bg-white text-[#0D382C] shadow-sm ring-1 ring-[#0D382C]/[0.08] transition-transform duration-300 group-hover:-translate-y-0.5">
                    <Icon className="h-5 w-5 stroke-[2]" />
                  </div>
                  <div className="min-w-0 flex-1">
                    <div className="flex items-center justify-between gap-2">
                      <span className="font-mono text-[11px] font-bold tracking-wider text-[#0D382C]/65">
                        0{idx + 1} / 06
                      </span>
                    </div>
                    <h3 className="mt-1.5 text-base font-bold leading-snug text-slate-950 sm:text-lg">
                      {title}
                    </h3>
                    <p className="mt-2 text-sm leading-relaxed text-slate-600 sm:text-[15px]">
                      {desc}
                    </p>
                  </div>
                </div>
              </Reveal>
            ))}
          </div>
        </div>
      </div>
    </section>
  );
}
