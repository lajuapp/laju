'use client';

import { Mail } from 'lucide-react';
import { EditorialPageHero } from '@/components/EditorialPageHero';
import { useLanguage } from '@/context/LanguageContext';
import { Reveal } from '@/components/landing/Reveal';

export function HelpContent() {
  const { t } = useLanguage();

  return (
    <div className="min-h-screen bg-[#F5F4EF] py-12 sm:py-20">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <EditorialPageHero
          titleLine1={t('help_hero_title_line1')}
          titleLine2={t('help_hero_title_line2')}
          description={t('help_hero_desc')}
          guarantees={[
            t('help_guarantee1'),
            t('help_guarantee2'),
            t('help_guarantee3'),
            t('help_guarantee4'),
          ]}
          image="/images/bantuan-support.jpg"
          imageAlt="LAJU Bantuan dan Dukungan Pelanggan"
        >
          <a
            href="mailto:support@laju.chat"
            className="tactile-btn group inline-flex min-h-12 items-center gap-2 rounded-full bg-[#0D382C] px-6 py-3 text-xs font-bold text-white shadow-[0_12px_28px_-10px_rgba(13,56,44,0.45)] hover:bg-[#134E3E] sm:text-sm"
          >
            <Mail className="h-4 w-4" />
            <span>{t('help_cta_contact')}</span>
          </a>
          <a
            href="#rincian-faq"
            className="tactile-btn inline-flex min-h-12 items-center gap-2 rounded-full border border-[#D8D6CC] bg-white/75 px-5 py-3 text-xs font-bold text-slate-700 hover:border-[#0D382C]/30 hover:bg-white sm:text-sm"
          >
            <span>{t('help_cta_faq')}</span>
          </a>
        </EditorialPageHero>

        {/* Detailed FAQ */}
        <div
          id="rincian-faq"
          className="mx-auto w-full max-w-5xl space-y-10 border-t border-[#EAE8DE] pt-12 text-left"
        >
          <Reveal className="border-b border-[#EAE8DE] pb-6">
            <h2 className="text-2xl font-black tracking-tight text-slate-900 sm:text-3xl">
              {t('help_articles_title')}
            </h2>
            <p className="mt-1.5 text-xs text-slate-500 sm:text-sm">
              {t('help_articles_sub')}
            </p>
          </Reveal>

          <div className="divide-y divide-[#EAE8DE]">
            <Reveal className="space-y-3 py-7 first:pt-0">
              <h3 className="text-base font-bold text-slate-900 sm:text-lg">
                {t('help_faq1_title')}
              </h3>
              <p className="max-w-3xl text-sm font-normal leading-relaxed text-slate-600 sm:text-base">
                {t('help_faq1_desc')}
              </p>
              <div className="mt-3 max-w-3xl border-l-2 border-laju-500 py-1 pl-4 text-xs leading-relaxed text-slate-600 sm:text-sm">
                <strong className="mb-0.5 block text-slate-900">{t('help_faq1_tip_label')}</strong>
                {t('help_faq1_tip')}
              </div>
            </Reveal>

            <Reveal className="space-y-3 py-7">
              <h3 className="text-base font-bold text-slate-900 sm:text-lg">
                {t('help_faq2_title')}
              </h3>
              <p className="max-w-3xl text-sm font-normal leading-relaxed text-slate-600 sm:text-base">
                {t('help_faq2_desc')}
              </p>
            </Reveal>

            <Reveal className="space-y-3 py-7">
              <h3 className="text-base font-bold text-slate-900 sm:text-lg">
                {t('help_faq3_title')}
              </h3>
              <p className="max-w-3xl text-sm font-normal leading-relaxed text-slate-600 sm:text-base">
                {t('help_faq3_desc')}
              </p>
            </Reveal>

            <Reveal className="space-y-3 py-7">
              <h3 className="text-base font-bold text-slate-900 sm:text-lg">
                {t('help_faq4_title')}
              </h3>
              <p className="max-w-3xl text-sm font-normal leading-relaxed text-slate-600 sm:text-base">
                {t('help_faq4_desc')}
              </p>
            </Reveal>

            <Reveal className="space-y-3 py-7 last:pb-0">
              <h3 className="text-base font-bold text-slate-900 sm:text-lg">
                {t('help_faq5_title')}
              </h3>
              <p className="max-w-3xl text-sm font-normal leading-relaxed text-slate-600 sm:text-base">
                {t('help_faq5_desc')}
              </p>
            </Reveal>
          </div>

          <Reveal className="rounded-[2rem] border border-white/10 bg-[#0D382C] p-7 text-left text-white shadow-[0_24px_60px_-36px_rgba(13,56,44,0.65)] sm:p-8">
            <h3 className="mb-2 text-xl font-bold">{t('help_contact_box_title')}</h3>
            <p className="mb-6 max-w-xl text-sm leading-relaxed text-white/75">
              {t('help_contact_box_desc')}
            </p>
            <div className="flex flex-wrap items-center gap-4">
              <div className="rounded-xl border border-white/15 bg-white/[0.07] px-4 py-2.5 font-mono text-sm font-bold text-[#B9DCC8]">
                support@laju.chat
              </div>
              <a
                href="mailto:support@laju.chat"
                className="tactile-btn inline-flex items-center gap-2 rounded-full bg-[#F5F4EF] px-5 py-2.5 text-xs font-bold text-[#0D382C] hover:bg-white sm:text-sm"
              >
                <Mail className="h-4 w-4" />
                <span>{t('help_send_email_btn')}</span>
              </a>
            </div>
          </Reveal>
        </div>
      </div>
    </div>
  );
}
