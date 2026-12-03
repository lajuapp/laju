const { PrismaClient } = require('@prisma/client');
const bcrypt = require('bcryptjs');
const crypto = require('crypto');

const prisma = new PrismaClient();

const DEMO_RECOVERY_SECRET =
  process.env.PLAYSTORE_DEMO_SECRET ||
  '7c102a72464e046d5702f696055ff4d8cca9dfc7d28c8b5cdafce0b73f28eba1';
const DEMO_PIN = process.env.PLAYSTORE_DEMO_PIN || '123456';

async function main() {
  const identityPublicKey = crypto
    .createHash('sha256')
    .update(DEMO_RECOVERY_SECRET.trim().toLowerCase())
    .digest('hex');

  const salt = await bcrypt.genSalt(10);
  const hashedPin = await bcrypt.hash(DEMO_PIN, salt);

  // 1. Upsert Play Store Reviewer Demo Account
  const demoUser = await prisma.user.upsert({
    where: { username: 'playstore_reviewer' },
    update: {
      identityPublicKey,
      twoFactorPin: hashedPin,
      status: 'ACTIVE',
      twoFactorEnabled: false,
    },
    create: {
      username: 'playstore_reviewer',
      identityPublicKey,
      twoFactorPin: hashedPin,
      status: 'ACTIVE',
      twoFactorEnabled: false,
    },
  });

  // Ensure no lingering active devices lock the demo account on initial setup
  await prisma.device.updateMany({
    where: { userId: demoUser.id, status: 'ACTIVE' },
    data: { status: 'INACTIVE', revokedAt: new Date() },
  });

  // 2. Upsert a friendly support contact so the reviewer sees an active conversation
  const supportKey = crypto
    .createHash('sha256')
    .update('laju_official_support_demo_contact_v1')
    .digest('hex');

  const supportUser = await prisma.user.upsert({
    where: { username: 'laju_support' },
    update: { status: 'ACTIVE' },
    create: {
      username: 'laju_support',
      identityPublicKey: supportKey,
      status: 'ACTIVE',
      twoFactorEnabled: false,
    },
  });

  // 3. Create a personal conversation if one doesn't exist yet
  const existingConv = await prisma.conversation.findFirst({
    where: {
      type: 'PERSONAL',
      AND: [
        { members: { some: { userId: demoUser.id } } },
        { members: { some: { userId: supportUser.id } } },
      ],
    },
  });

  if (!existingConv) {
    await prisma.conversation.create({
      data: {
        type: 'PERSONAL',
        title: 'LAJU Support',
        members: {
          create: [
            { userId: demoUser.id, role: 'MEMBER' },
            { userId: supportUser.id, role: 'MEMBER' },
          ],
        },
      },
    });
  }

  console.log('Play Store demo account seeded successfully:');
  console.log(`- Username: ${demoUser.username} (id: ${demoUser.id})`);
  console.log(`- Recovery Key: ${DEMO_RECOVERY_SECRET}`);
  console.log(`- 6-Digit PIN: ${DEMO_PIN}`);
}

main()
  .catch((e) => {
    console.error('Failed to seed Play Store demo account:', e);
    process.exit(1);
  })
  .finally(async () => {
    await prisma.$disconnect();
  });
