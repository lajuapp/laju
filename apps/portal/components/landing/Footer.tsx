'use client';

import Link from 'next/link';
import Image from 'next/image';
import { useLanguage } from '@/context/LanguageContext';

export function Footer() {
  const { t } = useLanguage();

  return (
    <footer className="border-t border-[#EAE8DE] bg-white py-14 text-xs text-slate-600 sm:py-16">
      <div className="mx-auto max-w-7xl px-4 sm:px-6 lg:px-8">
        <div className="grid grid-cols-1 gap-10 pb-10 border-b border-[#EAE8DE] md:grid-cols-12">
          {/* Brand Column */}
          <div className="space-y-4 md:col-span-5">
            <Link href="/" className="inline-flex items-center gap-2.5">
              <div className="relative h-8 w-8 overflow-hidden rounded-lg bg-slate-900 p-0.5 shadow-xs">
                <Image
                  src="/images/logo_icon.png"
                  alt="LAJU Messenger"
                  width={32}
                  height={32}
                  className="h-full w-full object-contain"
                />
              </div>
              <span className="font-sans text-xl font-black tracking-tight text-slate-900">
                LAJU
              </span>
            </Link>
            <p className="max-w-sm text-sm leading-relaxed text-slate-600">
              {t('footer_tagline')}
            </p>
          </div>

          {/* Product */}
          <div className="space-y-3 md:col-span-2">
            <h3 className="font-mono text-[11px] font-bold uppercase tracking-wider text-slate-900">
              {t('footer_col_product')}
            </h3>
            <ul className="space-y-2.5 text-sm font-medium text-slate-600">
              <li>
                <Link href="/#fitur" className="hover:text-[#0D382C] transition-colors">
                  {t('nav_features')}
                </Link>
              </li>
              <li>
                <Link href="/download" className="hover:text-[#0D382C] transition-colors">
                  {t('nav_download')}
                </Link>
              </li>
              <li>
                <Link href="/about" className="hover:text-[#0D382C] transition-colors">
                  {t('footer_about')}
                </Link>
              </li>
            </ul>
          </div>

          {/* Trust & Legal */}
          <div className="space-y-3 md:col-span-3">
            <h3 className="font-mono text-[11px] font-bold uppercase tracking-wider text-slate-900">
              {t('footer_col_trust')}
            </h3>
            <ul className="space-y-2.5 text-sm font-medium text-slate-600">
              <li>
                <Link href="/privacy" className="hover:text-[#0D382C] transition-colors">
                  {t('footer_privacy')}
                </Link>
              </li>
              <li>
                <Link href="/terms" className="hover:text-[#0D382C] transition-colors">
                  {t('footer_terms')}
                </Link>
              </li>
              <li>
                <Link href="/help" className="hover:text-[#0D382C] transition-colors">
                  {t('footer_help')}
                </Link>
              </li>
            </ul>
          </div>

          {/* Resources */}
          <div className="space-y-3 md:col-span-2">
            <h3 className="font-mono text-[11px] font-bold uppercase tracking-wider text-slate-900">
              {t('footer_col_resources')}
            </h3>
            <ul className="space-y-2.5 text-sm font-medium text-slate-600">
              <li>
                <a
                  href="https://github.com/lajuapp/laju"
                  target="_blank"
                  rel="noopener noreferrer"
                  className="hover:text-[#0D382C] transition-colors"
                >
                  {t('footer_github')}
                </a>
              </li>
              <li>
                <a href="/llms.txt" className="font-mono text-xs hover:text-[#0D382C] transition-colors">
                  llms.txt
                </a>
              </li>
              <li>
                <a href="/sitemap.xml" className="font-mono text-xs hover:text-[#0D382C] transition-colors">
                  sitemap.xml
                </a>
              </li>
            </ul>
          </div>
        </div>

        <div className="flex flex-col items-center justify-between gap-4 pt-8 text-xs text-slate-500 sm:flex-row">
          <div>{t('footer_copyright')}</div>
          <div className="font-mono text-[11px] text-slate-400">
            E2EE • Double Ratchet • Zero Trackers
          </div>
        </div>
      </div>
    </footer>
  );
}
