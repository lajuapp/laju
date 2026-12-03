import { HeroSection } from '@/components/landing/HeroSection';
import { ManifestoSection } from '@/components/landing/ManifestoSection';
import { CipherSignatureSection } from '@/components/landing/CipherSignatureSection';
import { FeaturesSection } from '@/components/landing/FeaturesSection';
import { SecuritySection } from '@/components/landing/SecuritySection';
import { DisappearingMessagesSection } from '@/components/landing/DisappearingMessagesSection';
import { DownloadCTA } from '@/components/landing/DownloadCTA';
import { StoryProgressRail } from '@/components/landing/StoryProgressRail';

export default function HomePage() {
  return (
    <>
      <StoryProgressRail />
      <HeroSection />
      <ManifestoSection />
      <CipherSignatureSection />
      <FeaturesSection />
      <SecuritySection />
      <DisappearingMessagesSection />
      <DownloadCTA />
    </>
  );
}
