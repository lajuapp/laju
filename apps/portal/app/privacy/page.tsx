import type { Metadata } from 'next';
import { PrivacyContent } from '@/components/privacy/PrivacyContent';
import { buildPageMetadata } from '@/lib/seo';

export const metadata: Metadata = buildPageMetadata({
  title: 'Kebijakan Privasi & Arsitektur Keamanan | LAJU Messenger',
  description:
    'Kebijakan privasi LAJU Messenger: tanpa nomor HP wajib, enkripsi end-to-end Double Ratchet, zero-knowledge relay server, dan bebas pelacak pihak ketiga.',
  path: '/privacy',
  keywords: ['kebijakan privasi LAJU', 'enkripsi end-to-end', 'keamanan chat', 'zero knowledge messenger'],
});

export default function PrivacyPage() {
  return <PrivacyContent />;
}
