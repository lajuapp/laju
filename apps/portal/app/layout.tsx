import type { Metadata, Viewport } from 'next';
import { Plus_Jakarta_Sans, JetBrains_Mono } from 'next/font/google';
import './globals.css';
import { Navbar } from '@/components/landing/Navbar';
import { Footer } from '@/components/landing/Footer';
import { LanguageProvider } from '@/context/LanguageContext';
import { SmoothScrollProvider } from '@/components/motion/SmoothScrollProvider';
import { RouteProgressBar } from '@/components/motion/RouteProgressBar';
import { getSafeAppUrl, SITE_URL } from '@/lib/seo';

const plusJakartaSans = Plus_Jakarta_Sans({
  subsets: ['latin'],
  weight: ['400', '500', '600', '700', '800'],
  variable: '--font-sans',
  display: 'swap',
});

const jetbrainsMono = JetBrains_Mono({
  subsets: ['latin'],
  weight: ['400', '500', '600', '700'],
  variable: '--font-mono',
  display: 'swap',
});

const safeAppUrl = getSafeAppUrl();

export const viewport: Viewport = {
  themeColor: '#0D382C',
  width: 'device-width',
  initialScale: 1,
};

export const metadata: Metadata = {
  title: {
    default: 'LAJU Messenger | Ruang Obrolan Aman & Privasi Terjaga',
    template: '%s | LAJU Messenger',
  },
  description:
    'Aplikasi pesan instan dan panggilan suara/video jernih dengan privasi penuh, terenkripsi end-to-end langsung dari HP kamu, tanpa nomor HP, bebas iklan, dan ringan.',
  keywords: [
    'LAJU Messenger',
    'aplikasi chat aman',
    'enkripsi end-to-end',
    'chat tanpa nomor HP',
    'private messenger indonesia',
    'encrypted calls',
    'disappearing messages',
    'zero-knowledge chat',
  ],
  metadataBase: safeAppUrl,
  alternates: {
    canonical: SITE_URL,
  },
  openGraph: {
    title: 'LAJU Messenger | Ruang Obrolan Aman & Privasi Terjaga',
    description:
      'Aplikasi pesan instan dan panggilan suara/video jernih dengan privasi penuh, terenkripsi end-to-end langsung dari HP kamu, bebas iklan, dan ringan.',
    url: SITE_URL,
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
    title: 'LAJU Messenger | Ruang Obrolan Aman & Privasi Terjaga',
    description:
      'Aplikasi pesan instan dan panggilan suara/video jernih dengan privasi penuh, terenkripsi end-to-end langsung dari HP kamu, bebas iklan, dan ringan.',
    images: ['/images/hero-phone.jpg'],
  },
  robots: {
    index: true,
    follow: true,
    googleBot: {
      index: true,
      follow: true,
      'max-snippet': -1,
      'max-image-preview': 'large',
      'max-video-preview': -1,
    },
  },
  icons: {
    icon: '/images/logo_icon.png',
    apple: '/images/logo_icon.png',
  },
};

const jsonLd = {
  '@context': 'https://schema.org',
  '@graph': [
    {
      '@type': 'Organization',
      '@id': `${SITE_URL}/#organization`,
      name: 'LAJU Messenger',
      url: SITE_URL,
      logo: `${SITE_URL}/images/logo_icon.png`,
      sameAs: ['https://github.com/lajuapp/laju'],
    },
    {
      '@type': 'WebSite',
      '@id': `${SITE_URL}/#website`,
      url: SITE_URL,
      name: 'LAJU Messenger',
      publisher: { '@id': `${SITE_URL}/#organization` },
      inLanguage: ['id', 'en', 'ja', 'ru', 'zh'],
    },
    {
      '@type': 'SoftwareApplication',
      name: 'LAJU Messenger',
      operatingSystem: 'Android, iOS',
      applicationCategory: 'CommunicationApplication',
      offers: {
        '@type': 'Offer',
        price: '0',
        priceCurrency: 'IDR',
      },
      description:
        'Aplikasi pesan instan dan panggilan suara/video terenkripsi end-to-end tanpa nomor telepon, bebas iklan, dan bebas pelacak.',
      url: `${SITE_URL}/download`,
    },
  ],
};

export default function RootLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <html
      lang="id"
      className={`${plusJakartaSans.variable} ${jetbrainsMono.variable}`}
    >
      <body className="min-h-screen flex flex-col bg-[#F5F4EF] text-slate-900 font-sans antialiased selection:bg-[#0D382C] selection:text-white">
        <script
          type="application/ld+json"
          dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd) }}
        />
        <LanguageProvider>
          <SmoothScrollProvider>
            <a
              href="#main-content"
              className="sr-only focus:not-sr-only focus:fixed focus:left-4 focus:top-4 focus:z-[200] focus:rounded-full focus:bg-[#0D382C] focus:px-5 focus:py-2.5 focus:text-xs focus:font-bold focus:text-white focus:shadow-lg"
            >
              Skip to main content
            </a>
            <RouteProgressBar />
            <Navbar />
            <main id="main-content" className="flex-1">
              {children}
            </main>
            <Footer />
          </SmoothScrollProvider>
        </LanguageProvider>
      </body>
    </html>
  );
}
