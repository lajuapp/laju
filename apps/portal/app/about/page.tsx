import type { Metadata } from 'next';
import { AboutContent } from '@/components/about/AboutContent';
import { buildPageMetadata } from '@/lib/seo';

export const metadata: Metadata = buildPageMetadata({
  title: 'Tentang LAJU Messenger | Filosofi Ruang Obrolan Aman & Privat',
  description:
    'Pelajari visi dan misi LAJU Messenger dalam membangun ruang komunikasi terenkripsi end-to-end tanpa nomor telepon, bebas iklan, dan bebas pelacakan data.',
  path: '/about',
  keywords: ['tentang LAJU Messenger', 'aplikasi chat privasi', 'open source messenger', 'zero-knowledge chat'],
});

export default function AboutPage() {
  return <AboutContent />;
}
