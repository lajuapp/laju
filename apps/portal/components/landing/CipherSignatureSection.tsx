'use client';

import { useState, useEffect } from 'react';
import { Lock, Unlock, ShieldCheck, KeyRound } from 'lucide-react';
import { useLanguage } from '@/context/LanguageContext';
import { Reveal } from './Reveal';

const CIPHER_GLYPHS = '0123456789abcdef•:#*';
const SAMPLE_CIPHERTEXT =
  'v2::dr::9f4a8c12e0b77a3d • iv:7c19e2 • tag:88b1f0e3a92d4c11 • relay:zero-knowledge-payload-sealed';

export function CipherSignatureSection() {
  const { t } = useLanguage();
  const [mode, setMode] = useState<'plain' | 'encrypted'>('plain');
  const plainText = t('cipher_sample_msg');
  const [displayText, setDisplayText] = useState(plainText);

  useEffect(() => {
    const target = mode === 'plain' ? plainText : SAMPLE_CIPHERTEXT;
    const prefersReduced =
      typeof window !== 'undefined' &&
      window.matchMedia('(prefers-reduced-motion: reduce)').matches;

    if (prefersReduced) {
      setDisplayText(target);
      return;
    }

    let frame = 0;
    const totalFrames = 14;
    const interval = window.setInterval(() => {
      frame += 1;
      if (frame >= totalFrames) {
        setDisplayText(target);
        window.clearInterval(interval);
        return;
      }
      const progress = frame / totalFrames;
      const lockedCount = Math.floor(target.length * progress);
      let next = '';
      for (let i = 0; i < target.length; i += 1) {
        if (i < lockedCount || target[i] === ' ') {
          next += target[i];
        } else {
          next += CIPHER_GLYPHS[(i * 7 + frame * 3) % CIPHER_GLYPHS.length];
        }
      }
      setDisplayText(next);
    }, 26);

    return () => window.clearInterval(interval);
  }, [mode, plainText]);

  const isEncrypted = mode === 'encrypted';

  return (
    <section
      id="cipher-proof"
      aria-labelledby="cipher-signature-heading"
      className="relative overflow-hidden border-t border-[#EAE8DE] bg-[#F5F4EF] py-20 sm:py-24 lg:py-28"
    >
      <div className="mx-auto max-w-7xl px-5 sm:px-8 lg:px-8">
        <div className="grid grid-cols-1 items-center gap-10 lg:grid-cols-12 lg:gap-14">
          <Reveal direction="left" className="space-y-5 text-left lg:col-span-5">
            <p className="font-mono text-[10px] font-bold uppercase tracking-[0.22em] text-[#0D382C] sm:text-xs">
              {t('story_ch02_num')} • {t('cipher_tag')}
            </p>
            <h2
              id="cipher-signature-heading"
              className="text-3xl font-black leading-[1.08] tracking-tight text-slate-900 sm:text-4xl lg:text-5xl"
            >
              {t('cipher_title_line1')}
              <br />
              <span className="text-[#0D382C]">{t('cipher_title_line2')}</span>
            </h2>
            <p className="max-w-lg text-sm leading-relaxed text-slate-600 sm:text-base sm:leading-7">
              {t('cipher_subtitle')}
            </p>

            {/* Tactile Mode Switcher */}
            <div
              role="tablist"
              aria-label={t('cipher_tag')}
              className="inline-flex flex-wrap gap-2 rounded-2xl border border-[#EAE8DE] bg-white p-1.5 shadow-sm"
            >
              <button
                type="button"
                role="tab"
                aria-selected={mode === 'plain'}
                onClick={() => setMode('plain')}
                className={`inline-flex min-h-[44px] items-center gap-2 rounded-xl px-4 py-2 text-xs font-bold transition-all duration-200 sm:text-sm ${
                  mode === 'plain'
                    ? 'bg-[#0D382C] text-white shadow-sm'
                    : 'text-slate-600 hover:bg-[#F5F4EF] hover:text-slate-900'
                }`}
              >
                <Unlock className="h-3.5 w-3.5" />
                <span>{t('cipher_mode_plain')}</span>
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={mode === 'encrypted'}
                onClick={() => setMode('encrypted')}
                className={`inline-flex min-h-[44px] items-center gap-2 rounded-xl px-4 py-2 text-xs font-bold transition-all duration-200 sm:text-sm ${
                  mode === 'encrypted'
                    ? 'bg-[#0B1015] text-[#6EE7B7] shadow-sm'
                    : 'text-slate-600 hover:bg-[#F5F4EF] hover:text-slate-900'
                }`}
              >
                <Lock className="h-3.5 w-3.5" />
                <span>{t('cipher_mode_encrypted')}</span>
              </button>
            </div>
          </Reveal>

          <Reveal direction="right" delay={100} className="lg:col-span-7">
            <div
              className={`relative overflow-hidden rounded-[2rem] border p-6 transition-colors duration-500 sm:p-9 ${
                isEncrypted
                  ? 'border-slate-800 bg-[#0B1015] text-white shadow-[0_30px_80px_-40px_rgba(11,16,21,0.75)]'
                  : 'border-[#E1DED3] bg-white text-slate-900 shadow-[0_24px_65px_-38px_rgba(15,23,42,0.28)]'
              }`}
            >
              {/* Top status bar */}
              <div
                className={`flex flex-wrap items-center justify-between gap-3 border-b pb-4 ${
                  isEncrypted ? 'border-slate-800' : 'border-[#EAE8DE]'
                }`}
              >
                <div className="flex items-center gap-2.5">
                  <span
                    className={`inline-flex h-8 w-8 items-center justify-center rounded-xl ${
                      isEncrypted
                        ? 'bg-emerald-500/15 text-emerald-400'
                        : 'bg-[#EEF3EF] text-[#0D382C]'
                    }`}
                  >
                    {isEncrypted ? (
                      <Lock className="h-4 w-4" />
                    ) : (
                      <ShieldCheck className="h-4 w-4" />
                    )}
                  </span>
                  <div>
                    <div className="text-xs font-bold sm:text-sm">
                      {t('cipher_sample_sender')}
                    </div>
                    <div
                      className={`font-mono text-[11px] ${
                        isEncrypted ? 'text-emerald-400/90' : 'text-[#0D382C]'
                      }`}
                    >
                      {isEncrypted ? 'E2EE_SEALED_PAYLOAD' : 'VERIFIED_DEVICE_SESSION'}
                    </div>
                  </div>
                </div>

                <span
                  className={`inline-flex items-center gap-1.5 rounded-full px-3 py-1 font-mono text-[11px] font-semibold ${
                    isEncrypted
                      ? 'bg-slate-900 text-emerald-300 ring-1 ring-emerald-500/30'
                      : 'bg-[#EEF3EF] text-[#0D382C]'
                  }`}
                >
                  <KeyRound className="h-3 w-3" />
                  <span>256-bit</span>
                </span>
              </div>

              {/* Message Stage */}
              <div className="py-7 sm:py-9">
                <div
                  className={`rounded-2xl p-5 transition-colors duration-300 sm:p-6 ${
                    isEncrypted
                      ? 'bg-slate-900/90 ring-1 ring-slate-800'
                      : 'bg-[#F5F4EF] ring-1 ring-[#EAE8DE]'
                  }`}
                >
                  <p
                    className={`min-h-[5.5rem] break-words text-sm leading-7 sm:min-h-[4.5rem] sm:text-base ${
                      isEncrypted
                        ? 'font-mono text-emerald-300/95'
                        : 'font-sans font-medium text-slate-800'
                    }`}
                  >
                    {displayText}
                  </p>
                </div>
              </div>

              {/* Bottom cryptographic metadata */}
              <div
                className={`flex flex-col gap-2 border-t pt-4 font-mono text-[11px] sm:flex-row sm:items-center sm:justify-between ${
                  isEncrypted
                    ? 'border-slate-800 text-slate-400'
                    : 'border-[#EAE8DE] text-slate-500'
                }`}
              >
                <span>{t('cipher_meta_key')}</span>
                <span>{isEncrypted ? t('cipher_meta_server') : 'key_id: 0x8F4C…E91A'}</span>
              </div>
            </div>
          </Reveal>
        </div>
      </div>
    </section>
  );
}
