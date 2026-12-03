'use client';

import Link from 'next/link';
import { ArrowLeft, Download } from 'lucide-react';
import { useLanguage } from '@/context/LanguageContext';

export default function NotFound() {
  const { t } = useLanguage();

  return (
    <section className="flex min-h-[70vh] items-center justify-center bg-[#F5F4EF] px-5 py-20">
      <div className="mx-auto max-w-xl text-center">
        <p className="font-mono text-xs font-bold uppercase tracking-[0.2em] text-[#0D382C]">
          {t('not_found_tag')}
        </p>
        <h1 className="mt-4 text-4xl font-black tracking-tight text-slate-950 sm:text-5xl">
          {t('not_found_title')}
        </h1>
        <p className="mt-4 text-sm leading-relaxed text-slate-600 sm:text-base">
          {t('not_found_desc')}
        </p>
        <div className="mt-8 flex flex-wrap items-center justify-center gap-3">
          <Link
            href="/"
            className="tactile-btn inline-flex min-h-[48px] items-center gap-2 rounded-full bg-[#0D382C] px-6 py-3 text-sm font-bold text-white shadow-sm hover:bg-[#134E3E]"
          >
            <ArrowLeft className="h-4 w-4" />
            <span>{t('not_found_home')}</span>
          </Link>
          <Link
            href="/download"
            className="tactile-btn inline-flex min-h-[48px] items-center gap-2 rounded-full border border-[#DEDAD0] bg-white px-6 py-3 text-sm font-bold text-slate-800 hover:bg-[#EAE8DE]/50"
          >
            <Download className="h-4 w-4" />
            <span>{t('nav_download')}</span>
          </Link>
        </div>
      </div>
    </section>
  );
}
