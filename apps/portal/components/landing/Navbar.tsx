'use client';

import { useState, useRef, useEffect } from 'react';
import Link from 'next/link';
import Image from 'next/image';
import { usePathname } from 'next/navigation';
import { ChevronDown, Globe, Download, Menu, X } from 'lucide-react';
import { useLanguage } from '@/context/LanguageContext';
import { supportedLocales } from '@/lib/i18n/translations';

export function Navbar() {
  const { locale, setLocale, t } = useLanguage();
  const pathname = usePathname();
  const [langMenuOpen, setLangMenuOpen] = useState(false);
  const [mobileOpen, setMobileOpen] = useState(false);
  const [scrolled, setScrolled] = useState(false);
  const menuRef = useRef<HTMLDivElement>(null);

  const navItems = [
    { href: '/', label: t('nav_home') },
    { href: '/#fitur', label: t('nav_features') },
    { href: '/privacy', label: t('nav_privacy') },
    { href: '/help', label: t('nav_help') },
    { href: '/about', label: t('nav_about') },
  ];

  useEffect(() => {
    const onScroll = () => setScrolled(window.scrollY > 12);
    onScroll();
    window.addEventListener('scroll', onScroll, { passive: true });
    return () => window.removeEventListener('scroll', onScroll);
  }, []);

  useEffect(() => {
    setMobileOpen(false);
  }, [pathname]);

  useEffect(() => {
    function handleClickOutside(event: MouseEvent) {
      if (menuRef.current && !menuRef.current.contains(event.target as Node)) {
        setLangMenuOpen(false);
      }
    }
    function handleKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') {
        setLangMenuOpen(false);
        setMobileOpen(false);
      }
    }
    document.addEventListener('mousedown', handleClickOutside);
    document.addEventListener('keydown', handleKeyDown);
    return () => {
      document.removeEventListener('mousedown', handleClickOutside);
      document.removeEventListener('keydown', handleKeyDown);
    };
  }, []);

  const isActive = (href: string) => {
    if (href === '/') return pathname === '/';
    if (href.startsWith('/#')) return false;
    return pathname === href || (href === '/about' && pathname === '/tentang') || (href === '/help' && pathname === '/bantuan');
  };

  return (
    <header
      className={`sticky top-0 z-50 w-full transition-all duration-300 ${
        scrolled
          ? 'border-b border-[#DEDAD0] bg-[#F5F4EF]/95 shadow-[0_8px_30px_-20px_rgba(15,23,42,0.22)] backdrop-blur-md'
          : 'border-b border-[#EAE8DE]/70 bg-[#F5F4EF]/88 backdrop-blur-md'
      }`}
    >
      <div className="mx-auto flex h-20 max-w-7xl items-center justify-between px-4 sm:px-6 lg:px-8">
        {/* Brand Logo */}
        <Link href="/" className="group flex items-center gap-3 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#0D382C] rounded-xl">
          <div className="relative h-10 w-10 overflow-hidden rounded-xl bg-slate-900 p-0.5 shadow-sm transition-transform duration-200 group-hover:scale-105">
            <Image
              src="/images/logo_icon.png"
              alt="LAJU Messenger"
              width={40}
              height={40}
              className="h-full w-full object-contain"
              priority
            />
          </div>
          <span className="font-sans text-2xl font-black tracking-tight text-slate-900">
            LAJU
          </span>
        </Link>

        {/* Center Nav Links (Desktop) */}
        <nav aria-label="Main Navigation" className="hidden items-center gap-1 text-sm md:flex sm:gap-1.5">
          {navItems.map((item) => {
            const active = isActive(item.href);
            return (
              <Link
                key={item.href}
                href={item.href}
                className={`rounded-full px-3.5 py-2 text-xs font-semibold transition-colors sm:text-sm ${
                  active
                    ? 'bg-[#0D382C]/10 text-[#0D382C]'
                    : 'text-slate-600 hover:bg-slate-200/60 hover:text-slate-900'
                }`}
              >
                {item.label}
              </Link>
            );
          })}
        </nav>

        {/* Right Actions */}
        <div className="flex items-center gap-2.5 sm:gap-3.5">
          {/* Language Switcher Dropdown */}
          <div className="relative" ref={menuRef}>
            <button
              type="button"
              onClick={() => setLangMenuOpen(!langMenuOpen)}
              className="flex min-h-[40px] items-center gap-1.5 rounded-xl border border-[#EAE8DE] bg-white px-3 py-1.5 text-xs font-bold text-slate-800 shadow-xs transition-all hover:bg-[#F5F4EF]"
              aria-label="Pilih Bahasa"
              aria-expanded={langMenuOpen}
            >
              <Globe className="h-3.5 w-3.5 text-slate-500" />
              <span>{locale.toUpperCase()}</span>
              <ChevronDown className={`h-3 w-3 text-slate-500 transition-transform ${langMenuOpen ? 'rotate-180' : ''}`} />
            </button>

            {langMenuOpen && (
              <div className="absolute right-0 z-50 mt-2 w-44 rounded-2xl border border-[#EAE8DE] bg-white p-1.5 text-xs shadow-xl">
                {supportedLocales.map((item) => (
                  <button
                    key={item.code}
                    type="button"
                    onClick={() => {
                      setLocale(item.code);
                      setLangMenuOpen(false);
                    }}
                    className={`flex w-full items-center justify-between rounded-xl px-3 py-2.5 text-left font-medium transition-colors ${
                      locale === item.code ? 'bg-laju-50 font-bold text-laju-800' : 'text-slate-700 hover:bg-[#EAE8DE]'
                    }`}
                  >
                    <span className="flex items-center gap-2">
                      <span className="text-sm">{item.flag}</span>
                      <span>{item.name}</span>
                    </span>
                  </button>
                ))}
              </div>
            )}
          </div>

          {/* Download Action Button */}
          <Link
            href="/download"
            className="tactile-btn hidden min-h-[42px] items-center gap-1.5 rounded-full bg-laju-500 px-4 py-2 text-xs font-bold text-white shadow-mint-glow-sm hover:bg-laju-600 hover:shadow-mint-glow sm:inline-flex sm:px-5 sm:text-sm"
          >
            <Download className="h-3.5 w-3.5 stroke-[2.5]" />
            <span>{t('nav_download')}</span>
          </Link>

          {/* Mobile Menu Toggle */}
          <button
            type="button"
            onClick={() => setMobileOpen(!mobileOpen)}
            className="inline-flex h-11 w-11 items-center justify-center rounded-xl border border-[#EAE8DE] bg-white text-slate-800 transition-colors hover:bg-[#EAE8DE]/60 md:hidden"
            aria-label={mobileOpen ? t('nav_menu_close') : t('nav_menu_open')}
            aria-expanded={mobileOpen}
          >
            {mobileOpen ? <X className="h-5 w-5" /> : <Menu className="h-5 w-5" />}
          </button>
        </div>
      </div>

      {/* Mobile Navigation Drawer */}
      {mobileOpen && (
        <div className="border-t border-[#EAE8DE] bg-[#F5F4EF] px-4 pb-6 pt-3 md:hidden">
          <nav aria-label="Mobile Navigation" className="flex flex-col space-y-1">
            {navItems.map((item) => {
              const active = isActive(item.href);
              return (
                <Link
                  key={item.href}
                  href={item.href}
                  onClick={() => setMobileOpen(false)}
                  className={`flex min-h-[46px] items-center rounded-2xl px-4 text-sm font-semibold transition-colors ${
                    active
                      ? 'bg-[#0D382C] text-white'
                      : 'text-slate-700 hover:bg-white hover:text-slate-950'
                  }`}
                >
                  {item.label}
                </Link>
              );
            })}
            <Link
              href="/download"
              onClick={() => setMobileOpen(false)}
              className="mt-2 flex min-h-[48px] items-center justify-center gap-2 rounded-full bg-[#0D382C] px-5 text-sm font-bold text-white shadow-sm"
            >
              <Download className="h-4 w-4" />
              <span>{t('nav_download')}</span>
            </Link>
          </nav>
        </div>
      )}
    </header>
  );
}
