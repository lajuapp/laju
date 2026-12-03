import type { MetadataRoute } from 'next';
import { SITE_URL } from '@/lib/seo';

export default function sitemap(): MetadataRoute.Sitemap {
  const now = new Date();
  const routes: Array<{
    path: string;
    changeFrequency: MetadataRoute.Sitemap[number]['changeFrequency'];
    priority: number;
  }> = [
    { path: '', changeFrequency: 'weekly', priority: 1.0 },
    { path: '/download', changeFrequency: 'weekly', priority: 0.9 },
    { path: '/privacy', changeFrequency: 'monthly', priority: 0.8 },
    { path: '/about', changeFrequency: 'monthly', priority: 0.8 },
    { path: '/help', changeFrequency: 'monthly', priority: 0.8 },
    { path: '/terms', changeFrequency: 'yearly', priority: 0.5 },
    { path: '/tentang', changeFrequency: 'monthly', priority: 0.7 },
    { path: '/bantuan', changeFrequency: 'monthly', priority: 0.7 },
  ];

  return routes.map((route) => ({
    url: `${SITE_URL}${route.path}`,
    lastModified: now,
    changeFrequency: route.changeFrequency,
    priority: route.priority,
  }));
}
