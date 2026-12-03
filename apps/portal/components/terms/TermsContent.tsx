'use client';

import {
  FileText,
  Key,
  Lock,
  ShieldCheck,
  AlertTriangle,
  HelpCircle,
  Download,
  Server,
} from 'lucide-react';
import Link from 'next/link';
import { useLanguage } from '@/context/LanguageContext';
import { EditorialPageHero } from '@/components/EditorialPageHero';
import { Reveal } from '@/components/landing/Reveal';

export function TermsContent() {
  const { t } = useLanguage();

  return (
    <div className="min-h-screen bg-[#F5F4EF] py-12 sm:py-20">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <EditorialPageHero
          titleLine1={t('terms_hero_title_line1')}
          titleLine2={t('terms_hero_title_line2')}
          description={t('terms_hero_desc')}
          guarantees={[
            t('terms_guarantee1'),
            t('terms_guarantee2'),
            t('terms_guarantee3'),
            t('terms_guarantee4'),
          ]}
          image="/images/security-notebook.jpg"
          imageAlt="LAJU Ketentuan Layanan yang Adil"
        >
          <Link
            href="/download"
            className="tactile-btn inline-flex min-h-12 items-center gap-2 rounded-full bg-[#0D382C] px-6 py-3 text-xs font-bold text-white shadow-[0_12px_28px_-10px_rgba(13,56,44,0.45)] hover:bg-[#134E3E] sm:text-sm"
          >
            <Download className="h-4 w-4 stroke-[2.5]" />
            <span>{t('terms_cta_download')}</span>
          </Link>
          <a
            href="#rincian-ketentuan"
            className="tactile-btn inline-flex min-h-12 items-center gap-2 rounded-full border border-[#D8D6CC] bg-white/75 px-5 py-3 text-xs font-bold text-slate-700 hover:border-[#0D382C]/30 hover:bg-white sm:text-sm"
          >
            <span>{t('terms_cta_details')}</span>
          </a>
        </EditorialPageHero>

        {/* Detailed Legal & Terms Articles */}
        <div
          id="rincian-ketentuan"
          className="mx-auto w-full max-w-5xl space-y-10 border-t border-[#EAE8DE] pt-12 text-left"
        >
          <Reveal className="border-b border-[#EAE8DE] pb-6">
            <h2 className="text-2xl font-black tracking-tight text-slate-900 sm:text-3xl">
              {t('terms_articles_title')}
            </h2>
            <p className="mt-1.5 text-xs text-slate-500 sm:text-sm">
              {t('terms_articles_sub')}
            </p>
          </Reveal>

          <div className="space-y-0">
            <Reveal className="space-y-4 border-b border-[#EAE8DE] py-7 first:pt-0">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-slate-900 sm:text-lg">
                <FileText className="h-5 w-5 text-laju-700" />
                <span>{t('terms_sec1_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-slate-600 sm:text-base">
                {t('terms_sec1_body')}
              </p>
            </Reveal>

            <Reveal className="space-y-4 border-b border-[#EAE8DE] py-7">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-slate-900 sm:text-lg">
                <Key className="h-5 w-5 text-laju-700" />
                <span>{t('terms_sec2_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-slate-600 sm:text-base">
                {t('terms_sec2_body')}
              </p>
            </Reveal>

            <Reveal className="space-y-4 border-b border-[#EAE8DE] py-7">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-slate-900 sm:text-lg">
                <Lock className="h-5 w-5 text-laju-700" />
                <span>{t('terms_sec3_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-slate-600 sm:text-base">
                {t('terms_sec3_body')}
              </p>
            </Reveal>

            <Reveal className="space-y-4 border-b border-[#EAE8DE] py-7">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-slate-900 sm:text-lg">
                <AlertTriangle className="h-5 w-5 text-amber-600" />
                <span>{t('terms_sec4_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-slate-600 sm:text-base">
                {t('terms_sec4_body')}
              </p>
            </Reveal>

            <Reveal className="space-y-4 border-b border-[#EAE8DE] py-7">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-slate-900 sm:text-lg">
                <Server className="h-5 w-5 text-laju-700" />
                <span>{t('terms_sec5_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-slate-600 sm:text-base">
                {t('terms_sec5_body')}
              </p>
            </Reveal>

            <Reveal className="space-y-4 border-b border-[#EAE8DE] py-7">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-slate-900 sm:text-lg">
                <ShieldCheck className="h-5 w-5 text-laju-700" />
                <span>{t('terms_sec6_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-slate-600 sm:text-base">
                {t('terms_sec6_body')}
              </p>
            </Reveal>

            <Reveal className="space-y-4 rounded-[2rem] border border-white/10 bg-[#0D382C] p-7 text-white shadow-[0_24px_60px_-36px_rgba(13,56,44,0.65)] sm:p-8">
              <h3 className="flex items-center gap-2.5 text-base font-bold text-white sm:text-lg">
                <HelpCircle className="h-5 w-5 text-[#B9DCC8]" />
                <span>{t('terms_sec7_title')}</span>
              </h3>
              <p className="max-w-4xl text-sm leading-relaxed text-white/75 sm:text-base">
                {t('terms_sec7_body')}
              </p>
              <div className="flex flex-wrap items-center gap-3 pt-1">
                <div className="rounded-xl border border-white/15 bg-white/[0.07] px-4 py-2.5 font-mono text-xs font-semibold text-[#B9DCC8]">
                  support@laju.chat
                </div>
                <a
                  href="mailto:support@laju.chat"
                  className="tactile-btn rounded-full bg-[#F5F4EF] px-5 py-2.5 text-xs font-bold text-[#0D382C] hover:bg-white"
                >
                  {t('help_send_email_btn')}
                </a>
              </div>
            </Reveal>
          </div>
        </div>
      </div>
    </div>
  );
}
