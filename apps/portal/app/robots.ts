import type { MetadataRoute } from 'next';
import { SITE_URL } from '@/lib/seo';

export default function robots(): MetadataRoute.Robots {
  return {
    rules: [
      {
        userAgent: '*',
        allow: ['/', '/download', '/about', '/privacy', '/help', '/terms', '/tentang', '/bantuan', '/llms.txt', '/llms-full.txt'],
        disallow: ['/join/', '/u/'],
      },
    ],
    sitemap: `${SITE_URL}/sitemap.xml`,
    host: SITE_URL,
  };
}
