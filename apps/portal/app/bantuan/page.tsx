import type { Metadata } from 'next';
import { HelpContent } from '@/components/help/HelpContent';
import { buildPageMetadata } from '@/lib/seo';

export const metadata: Metadata = buildPageMetadata({
  title: 'Pusat Bantuan & FAQ | LAJU Messenger',
  description:
    'Pertanyaan umum dan panduan penggunaan LAJU Messenger: chat tanpa nomor telepon, kunci chat biometrik & PIN, panggilan P2P terenkripsi, serta dukungan teknis.',
  path: '/bantuan',
});

export default function BantuanPage() {
  return <HelpContent />;
}
