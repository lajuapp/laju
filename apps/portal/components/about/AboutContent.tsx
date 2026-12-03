'use client';

import Link from 'next/link';
import { ExternalLink, Download } from 'lucide-react';
import { useLanguage } from '@/context/LanguageContext';
import { Reveal } from '@/components/landing/Reveal';

export function AboutContent() {
  const { t } = useLanguage();

  return (
    <div className="min-h-screen bg-[#F5F4EF] py-12 sm:py-20">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        {/* Editorial Header */}
        <Reveal direction="left" className="mb-12 max-w-4xl space-y-4 text-left sm:mb-16">
          <h1 className="text-[2.65rem] font-black leading-[1.04] tracking-[-0.045em] text-slate-950 sm:text-5xl lg:text-6xl">
            {t('about_hero_title')}
          </h1>
          <p className="max-w-3xl pt-2 text-base font-normal leading-relaxed text-slate-600 sm:text-xl">
            {t('about_hero_lead')}
          </p>
        </Reveal>

        {/* Atmospheric Scenery Image */}
        <Reveal className="mb-14 sm:mb-20">
          <figure>
            <div className="landing-image-frame relative overflow-hidden rounded-[2rem] border border-[#EAE8DE] bg-white shadow-[0_28px_70px_-42px_rgba(15,23,42,0.48)] sm:rounded-[2.5rem]">
              <img
                src="/images/disappearing-lake.jpg"
                alt="LAJU - Ruang percakapan yang tenang"
                className="h-72 w-full object-cover object-center sm:h-[420px] md:h-[500px] lg:h-[540px]"
              />
            </div>
            <figcaption className="mt-3.5 pl-1 text-left text-xs italic text-slate-500 sm:text-sm">
              {t('about_photo_caption')}
            </figcaption>
          </figure>
        </Reveal>

        {/* Editorial Prose Body */}
        <article className="max-w-4xl space-y-12 text-left sm:space-y-16">
          <Reveal className="space-y-4 border-b border-[#EAE8DE] pb-10">
            <h2 className="text-2xl font-black tracking-tight text-slate-900 sm:text-3xl">
              {t('about_section1_title')}
            </h2>
            <div className="space-y-4 text-base font-normal leading-relaxed text-slate-600 sm:text-lg">
              <p>{t('about_section1_p1')}</p>
              <p>{t('about_section1_p2')}</p>
            </div>
          </Reveal>

          <Reveal className="space-y-4 border-b border-[#EAE8DE] pb-10">
            <h2 className="text-2xl font-black tracking-tight text-slate-900 sm:text-3xl">
              {t('about_section2_title')}
            </h2>
            <div className="space-y-4 text-base font-normal leading-relaxed text-slate-600 sm:text-lg">
              <p>{t('about_section2_p1')}</p>
              <p>{t('about_section2_p2')}</p>
            </div>
          </Reveal>

          {/* Core Principles */}
          <Reveal className="space-y-6 border-b border-[#EAE8DE] pb-10 text-left">
            <div>
              <h2 className="text-2xl font-black tracking-tight text-slate-900 sm:text-3xl">
                {t('about_principles_title')}
              </h2>
              {t('about_principles_sub') && (
                <p className="mt-1.5 text-xs text-slate-600 sm:text-sm">
                  {t('about_principles_sub')}
                </p>
              )}
            </div>

            <div className="grid grid-cols-1 gap-8 pt-2 text-left sm:grid-cols-3">
              <div className="space-y-2 rounded-2xl border border-[#EAE8DE] bg-white/75 p-5">
                <div className="font-mono text-[11px] font-bold text-[#0D382C]/60">01</div>
                <h3 className="text-base font-bold text-slate-900 sm:text-lg">{t('about_principle1_title')}</h3>
                <p className="text-sm font-normal leading-relaxed text-slate-600">
                  {t('about_principle1_desc')}
                </p>
              </div>

              <div className="space-y-2 rounded-2xl border border-[#EAE8DE] bg-white/75 p-5">
                <div className="font-mono text-[11px] font-bold text-[#0D382C]/60">02</div>
                <h3 className="text-base font-bold text-slate-900 sm:text-lg">{t('about_principle2_title')}</h3>
                <p className="text-sm font-normal leading-relaxed text-slate-600">
                  {t('about_principle2_desc')}
                </p>
              </div>

              <div className="space-y-2 rounded-2xl border border-[#EAE8DE] bg-white/75 p-5">
                <div className="font-mono text-[11px] font-bold text-[#0D382C]/60">03</div>
                <h3 className="text-base font-bold text-slate-900 sm:text-lg">{t('about_principle3_title')}</h3>
                <p className="text-sm font-normal leading-relaxed text-slate-600">
                  {t('about_principle3_desc')}
                </p>
              </div>
            </div>
          </Reveal>

          {/* Open Source Callout */}
          <Reveal className="space-y-4 rounded-[2rem] bg-[#0D382C] p-8 text-white shadow-[0_24px_60px_-36px_rgba(13,56,44,0.65)] sm:p-10">
            <h3 className="text-2xl font-bold">{t('about_open_source_title')}</h3>
            <p className="max-w-2xl text-sm font-normal leading-relaxed text-white/80 sm:text-base">
              {t('about_open_source_closing')}
            </p>
            <div className="flex flex-wrap items-center gap-3 pt-2">
              <a
                href="https://github.com/lajuapp/laju"
                target="_blank"
                rel="noopener noreferrer"
                className="tactile-btn inline-flex min-h-[46px] items-center gap-2 rounded-full bg-[#F5F4EF] px-6 py-3 text-xs font-bold text-[#0D382C] hover:bg-white sm:text-sm"
              >
                <span>{t('about_github_link_text')}</span>
                <ExternalLink className="h-4 w-4" />
              </a>
              <Link
                href="/download"
                className="tactile-btn inline-flex min-h-[46px] items-center gap-2 rounded-full border border-white/25 px-6 py-3 text-xs font-bold text-white hover:bg-white/10 sm:text-sm"
              >
                <Download className="h-4 w-4" />
                <span>{t('nav_download')}</span>
              </Link>
            </div>
          </Reveal>
        </article>
      </div>
    </div>
  );
}
