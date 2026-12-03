import type { Metadata } from 'next';
import { HelpContent } from '@/components/help/HelpContent';
import { buildPageMetadata } from '@/lib/seo';

export const metadata: Metadata = buildPageMetadata({
  title: 'Pusat Bantuan & FAQ | LAJU Messenger',
  description:
    'Pertanyaan umum dan panduan penggunaan LAJU Messenger: chat tanpa nomor telepon, kunci chat biometrik & PIN, panggilan P2P terenkripsi, serta dukungan teknis.',
  path: '/help',
  keywords: ['bantuan LAJU Messenger', 'FAQ LAJU', 'cara pakai LAJU', 'lupa PIN LAJU'],
});

const faqJsonLd = {
  '@context': 'https://schema.org',
  '@type': 'FAQPage',
  mainEntity: [
    {
      '@type': 'Question',
      name: 'Apakah LAJU Messenger membutuhkan nomor telepon?',
      acceptedAnswer: {
        '@type': 'Answer',
        text: 'Tidak. LAJU Messenger menggunakan username unik dan kunci kriptografi perangkat sehingga Anda dapat berkomunikasi secara privat tanpa nomor HP atau verifikasi SMS.',
      },
    },
    {
      '@type': 'Question',
      name: 'Bagaimana keamanan pesan dan panggilan di LAJU?',
      acceptedAnswer: {
        '@type': 'Answer',
        text: 'Seluruh pesan dilindungi enkripsi end-to-end Double Ratchet dan panggilan suara/video berjalan melalui koneksi P2P terenkripsi tanpa rekaman server.',
      },
    },
  ],
};

export default function HelpPage() {
  return (
    <>
      <script
        type="application/ld+json"
        dangerouslySetInnerHTML={{ __html: JSON.stringify(faqJsonLd) }}
      />
      <HelpContent />
    </>
  );
}
