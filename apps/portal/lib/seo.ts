import type { Metadata } from 'next';

export function getSafeAppUrl(): URL {
  const raw = (process.env.NEXT_PUBLIC_APP_URL || '').trim();
  if (raw) {
    const formatted =
      raw.startsWith('http://') || raw.startsWith('https://') ? raw : `https://${raw}`;
    try {
      return new URL(formatted);
    } catch (_) {
      // fallback below
    }
  }
  return new URL('https://laju.chat');
}

export const SITE_URL = getSafeAppUrl().toString().replace(/\/$/, '');

export function buildPageMetadata({
  title,
  description,
  path,
  keywords,
}: {
  title: string;
  description: string;
  path: string;
  keywords?: string[];
}): Metadata {
  const canonicalUrl = `${SITE_URL}${path === '/' ? '' : path}`;
  const cleanTitle = title.replace(/\s*\|\s*LAJU Messenger\s*$/i, '').trim();
  const fullTitle = `${cleanTitle} | LAJU Messenger`;
  return {
    title: cleanTitle,
    description,
    keywords,
    alternates: {
      canonical: canonicalUrl,
    },
    openGraph: {
      title: fullTitle,
      description,
      url: canonicalUrl,
      siteName: 'LAJU Messenger',
      locale: 'id_ID',
      type: 'website',
      images: [
        {
          url: '/images/hero-phone.jpg',
          width: 1200,
          height: 630,
          alt: 'LAJU Messenger — Ruang Obrolan Aman & Privasi Terjaga',
        },
      ],
    },
    twitter: {
      card: 'summary_large_image',
      title,
      description,
      images: ['/images/hero-phone.jpg'],
    },
  };
}
