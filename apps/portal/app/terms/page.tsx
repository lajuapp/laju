import type { Metadata } from 'next';
import { TermsContent } from '@/components/terms/TermsContent';
import { buildPageMetadata } from '@/lib/seo';

export const metadata: Metadata = buildPageMetadata({
  title: 'Syarat & Ketentuan Layanan | LAJU Messenger',
  description:
    'Syarat dan ketentuan penggunaan aplikasi LAJU Messenger yang adil, transparan, dan menghormati hak privasi pengguna.',
  path: '/terms',
  keywords: ['syarat ketentuan LAJU', 'ketentuan layanan LAJU Messenger', 'lisensi LAJU'],
});

export default function TermsPage() {
  return <TermsContent />;
}
