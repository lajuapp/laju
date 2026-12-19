import { Logger } from '@nestjs/common';
import { PrismaClient } from '@prisma/client';
import Redis from 'ioredis';

const logger = new Logger('OutboxWorker');
const prisma = new PrismaClient();
const redisUrl = process.env.REDIS_URL || 'redis://localhost:6379';
const redis = new Redis(redisUrl, {
  lazyConnect: true,
  maxRetriesPerRequest: 3,
  retryStrategy: (times) => Math.min(times * 250, 5000),
});

let lastRedisErrLog = 0;
redis.on('error', (err: any) => {
  const now = Date.now();
  if (now - lastRedisErrLog > 5000) {
    lastRedisErrLog = now;
    logger.warn(`Worker Redis error: ${err?.message || err}`);
  }
});

process.on('unhandledRejection', (reason: any) => {
  logger.error(`Worker unhandledRejection: ${reason?.stack || reason}`);
});

process.on('uncaughtException', (err: any) => {
  logger.error(`Worker uncaughtException: ${err?.stack || err}`);
  // Exit non-zero so Docker / process supervisor restarts a clean worker instance
  isRunning = false;
  setTimeout(() => process.exit(1), 500).unref();
});

const CLEANUP_INTERVAL_MS = 15 * 60 * 1000; // 15 minutes
const OUTBOX_RETENTION_MS = 24 * 60 * 60 * 1000; // Keep processed outbox rows 24h max
const OTP_AUDIT_RETENTION_MS = 90 * 24 * 60 * 60 * 1000; // Keep OTP audit logs 90d max

let isRunning = true;
let lastCleanupAt = 0;

async function processOutboxBatch(): Promise<number> {
  try {
    const pendingEvents = await prisma.outboxEvent.findMany({
      where: { status: 'PENDING' },
      orderBy: { createdAt: 'asc' },
      take: 50,
    });

    if (pendingEvents.length === 0) {
      return 0;
    }

    const processedIds: string[] = [];

    for (const event of pendingEvents) {
      try {
        // MESSAGE_SENT is already dispatched in real-time to user:<id> & Gotify by MessagingService;
        // avoid redundant Redis broadcasts on unsubscribed channels and duplicate Gotify wakeups.
        if (event.eventType !== 'MESSAGE_SENT') {
          const channel = `conversation:${event.aggregateId}`;
          await redis.publish(
            channel,
            JSON.stringify({
              eventType: event.eventType,
              payload: JSON.parse(event.payload),
              timestamp: Date.now(),
            })
          );
        }
        processedIds.push(event.id);
      } catch (err: any) {
        logger.error(`Error processing event ${event.id}: ${err.message}`);
        await prisma.outboxEvent.update({
          where: { id: event.id },
          data: {
            retryCount: { increment: 1 },
            lastError: err.message,
            status: event.retryCount >= 5 ? 'FAILED' : 'PENDING',
          },
        });
      }
    }

    if (processedIds.length > 0) {
      await prisma.outboxEvent.updateMany({
        where: { id: { in: processedIds }, status: 'PENDING' },
        data: {
          status: 'PROCESSED',
          processedAt: new Date(),
        },
      });
      logger.debug(`Batch-processed ${processedIds.length} outbox event(s)`);
    }

    // Return actually processed count so poison-pill/failing batches trigger adaptive idle backoff
    return processedIds.length;
  } catch (err: any) {
    logger.error(`Error in outbox polling batch: ${err.message}`);
    await new Promise((resolve) => setTimeout(resolve, 3000));
    return 0;
  }
}

async function processDueScheduledMessages(): Promise<number> {
  try {
    const now = new Date();
    const stuckCutoff = new Date(now.getTime() - 2 * 60 * 1000);
    await (prisma as any).scheduledMessage
      ?.updateMany({
        where: { status: 'PROCESSING', updatedAt: { lt: stuckCutoff } },
        data: { status: 'PENDING' },
      })
      .catch(() => {});

    const due = await (prisma as any).scheduledMessage?.findMany({
      where: { status: 'PENDING', scheduledAt: { lte: now } },
      orderBy: { scheduledAt: 'asc' },
      take: 25,
    });

    if (!Array.isArray(due) || due.length === 0) return 0;

    let sentCount = 0;
    for (const record of due) {
      const claimed = await (prisma as any).scheduledMessage.updateMany({
        where: { id: record.id, status: 'PENDING' },
        data: { status: 'PROCESSING' },
      });
      if (!claimed || claimed.count === 0) continue;

      try {
        const member = await prisma.conversationMember.findFirst({
          where: { conversationId: record.conversationId, userId: record.senderUserId, leftAt: null },
        });
        if (!member) {
          await (prisma as any).scheduledMessage.update({
            where: { id: record.id },
            data: { status: 'FAILED', errorMessage: 'Sender is no longer a member of this conversation' },
          });
          continue;
        }

        const existingMsg = await prisma.message.findUnique({
          where: {
            senderDeviceId_clientMessageId: {
              senderDeviceId: record.senderDeviceId,
              clientMessageId: record.clientMessageId,
            },
          },
        });

        let createdMessage = existingMsg;
        if (!createdMessage) {
          const expiresAt =
            record.expiresInSeconds && record.expiresInSeconds > 0
              ? new Date(Date.now() + record.expiresInSeconds * 1000)
              : null;

          createdMessage = await prisma.$transaction(async (tx) => {
            const msg = await tx.message.create({
              data: {
                conversationId: record.conversationId,
                senderUserId: record.senderUserId,
                senderDeviceId: record.senderDeviceId,
                clientMessageId: record.clientMessageId,
                ciphertext: record.ciphertext,
                nonce: record.nonce,
                messageType: record.messageType || 'TEXT',
                state: 'SENT',
                expiresAt,
              },
            });
            await tx.conversationEvent.create({
              data: {
                conversationId: record.conversationId,
                eventType: 'MESSAGE_CREATED',
                payload: JSON.stringify({
                  messageId: msg.id,
                  sequence: msg.sequence,
                  senderUserId: record.senderUserId,
                  senderDeviceId: record.senderDeviceId,
                  messageType: msg.messageType,
                  createdAt: msg.createdAt,
                }),
              },
            });
            await tx.conversation.update({
              where: { id: record.conversationId },
              data: { updatedAt: new Date() },
            });
            return msg;
          });
        }

        await (prisma as any).scheduledMessage.update({
          where: { id: record.id },
          data: {
            status: 'SENT',
            sentMessageId: createdMessage.id,
            sentAt: new Date(),
            errorMessage: null,
          },
        });

        // Broadcast real-time NEW_MESSAGE / MESSAGE_SYNC / SCHEDULED_MESSAGE_SENT via Redis
        const [sender, recipientMembers] = await Promise.all([
          prisma.user.findUnique({ where: { id: record.senderUserId }, select: { username: true } }),
          prisma.conversationMember.findMany({
            where: { conversationId: record.conversationId, userId: { not: record.senderUserId }, leftAt: null },
            select: { userId: true, conversation: { select: { type: true } } },
          }),
        ]);
        const senderName = sender?.username || 'Seseorang';
        const isGroup = (recipientMembers[0] as any)?.conversation?.type === 'GROUP';
        const preview =
          createdMessage.messageType === 'TEXT'
            ? 'Pesan baru'
            : `Mengirim ${createdMessage.messageType.toLowerCase()}`;

        const msgPayload = {
          type: 'NEW_MESSAGE',
          conversationId: record.conversationId,
          isGroup,
          senderName,
          preview,
          messageId: createdMessage.id,
          message: {
            id: createdMessage.id,
            conversationId: record.conversationId,
            senderUserId: createdMessage.senderUserId,
            senderDeviceId: createdMessage.senderDeviceId,
            ciphertext: createdMessage.ciphertext,
            nonce: createdMessage.nonce,
            messageType: createdMessage.messageType,
            state: createdMessage.state,
            createdAt: createdMessage.createdAt,
            sequence: createdMessage.sequence,
            senderUser: { id: record.senderUserId, username: senderName },
          },
        };

        await redis
          .publish(`user:${record.senderUserId}`, JSON.stringify({ ...msgPayload, type: 'MESSAGE_SYNC', isSilent: true }))
          .catch(() => {});
        await redis
          .publish(
            `user:${record.senderUserId}`,
            JSON.stringify({
              type: 'SCHEDULED_MESSAGE_SENT',
              scheduledMessageId: record.id,
              conversationId: record.conversationId,
              messageId: createdMessage.id,
            })
          )
          .catch(() => {});
        for (const m of recipientMembers) {
          await redis.publish(`user:${m.userId}`, JSON.stringify(msgPayload)).catch(() => {});
        }
        sentCount++;
      } catch (err: any) {
        logger.error(`Failed to dispatch scheduled message ${record.id}: ${err?.message || err}`);
        await (prisma as any).scheduledMessage
          .update({
            where: { id: record.id },
            data: { status: 'FAILED', errorMessage: (err?.message || 'Error').substring(0, 500) },
          })
          .catch(() => {});
      }
    }
    return sentCount;
  } catch (err: any) {
    logger.warn(`Scheduled message worker error: ${err?.message || err}`);
    return 0;
  }
}

async function processDueEventReminders(): Promise<number> {
  try {
    const now = new Date();
    const oneHourAhead = new Date(now.getTime() + 60 * 60 * 1000);
    const fiveMinutesAgo = new Date(now.getTime() - 5 * 60 * 1000);

    const dueEvents = await (prisma as any).groupPlan?.findMany({
      where: {
        type: 'EVENT',
        status: 'ACTIVE',
        reminderSentAt: null,
        dueAt: {
          gte: fiveMinutesAgo,
          lte: oneHourAhead,
        },
      },
      take: 15,
    });

    if (!Array.isArray(dueEvents) || dueEvents.length === 0) return 0;

    let sent = 0;
    for (const ev of dueEvents) {
      const claimed = await (prisma as any).groupPlan.updateMany({
        where: { id: ev.id, reminderSentAt: null },
        data: { reminderSentAt: now },
      });
      if (!claimed || claimed.count === 0) continue;

      try {
        const device = await prisma.device.findFirst({
          where: { userId: ev.creatorId },
          orderBy: { createdAt: 'desc' },
          select: { id: true },
        });
        if (!device) continue;

        const minsLeft = Math.max(1, Math.round((new Date(ev.dueAt).getTime() - now.getTime()) / 60000));
        const meta = (ev.metadata && typeof ev.metadata === 'object' ? ev.metadata : {}) as Record<string, any>;
        const locPart = meta.location ? ` di ${meta.location}` : '';
        const reminderText = `⏰ Pengingat Acara: "${ev.title}" akan dimulai dalam ~${minsLeft} menit${locPart}.`;

        const msg = await prisma.message.create({
          data: {
            conversationId: ev.conversationId,
            senderUserId: ev.creatorId,
            senderDeviceId: device.id,
            clientMessageId: `event-rem-${ev.id}`,
            ciphertext: reminderText,
            nonce: 'event_reminder_v1',
            messageType: 'TEXT',
            state: 'SENT',
          },
        });

        const members = await prisma.conversationMember.findMany({
          where: { conversationId: ev.conversationId, leftAt: null },
          select: { userId: true },
        });
        const creator = await prisma.user.findUnique({
          where: { id: ev.creatorId },
          select: { username: true },
        });
        const senderName = creator?.username || 'Pengingat Grup';

        const payload = JSON.stringify({
          type: 'NEW_MESSAGE',
          conversationId: ev.conversationId,
          isGroup: true,
          senderName,
          preview: reminderText,
          messageId: msg.id,
          message: {
            id: msg.id,
            conversationId: ev.conversationId,
            senderUserId: ev.creatorId,
            senderDeviceId: device.id,
            ciphertext: msg.ciphertext,
            nonce: msg.nonce,
            messageType: msg.messageType,
            state: msg.state,
            createdAt: msg.createdAt,
            sequence: msg.sequence,
            senderUser: { id: ev.creatorId, username: senderName },
          },
        });

        for (const m of members) {
          await redis.publish(`user:${m.userId}`, payload).catch(() => {});
        }
        sent++;
      } catch (err: any) {
        logger.warn(`Failed to send event reminder for plan ${ev.id}: ${err?.message || err}`);
      }
    }
    return sent;
  } catch (err: any) {
    logger.warn(`Event reminder worker error: ${err?.message || err}`);
    return 0;
  }
}

async function runPeriodicCleanup() {
  const now = Date.now();
  if (now - lastCleanupAt < CLEANUP_INTERVAL_MS) return;
  lastCleanupAt = now;

  try {
    const nowDate = new Date(now);
    const outboxCutoff = new Date(now - OUTBOX_RETENTION_MS);
    const otpAuditCutoff = new Date(now - OTP_AUDIT_RETENTION_MS);

    const [prunedOutbox, expiredMsgs, expiredSessions, expiredOtps, prunedOtpAudits] = await Promise.all([
      prisma.outboxEvent
        .deleteMany({
          where: {
            status: 'PROCESSED',
            processedAt: { lt: outboxCutoff },
          },
        })
        .catch(() => ({ count: 0 })),
      prisma.message
        .deleteMany({
          where: {
            expiresAt: { lte: nowDate },
          },
        })
        .catch(() => ({ count: 0 })),
      prisma.session
        .deleteMany({
          where: {
            expiresAt: { lte: nowDate },
          },
        })
        .catch(() => ({ count: 0 })),
      prisma.otpCode
        .deleteMany({
          where: {
            expiresAt: { lte: nowDate },
          },
        })
        .catch(() => ({ count: 0 })),
      (prisma as any).externalOtpAudit
        ?.deleteMany({
          where: {
            createdAt: { lt: otpAuditCutoff },
          },
        })
        .catch(() => ({ count: 0 })) ?? Promise.resolve({ count: 0 }),
    ]);

    const total =
      prunedOutbox.count +
      expiredMsgs.count +
      expiredSessions.count +
      expiredOtps.count +
      prunedOtpAudits.count;
    if (total > 0) {
      logger.log(
        `Periodic cleanup: outbox=${prunedOutbox.count}, expiredMessages=${expiredMsgs.count}, expiredSessions=${expiredSessions.count}, expiredOtps=${expiredOtps.count}, oldOtpAudits=${prunedOtpAudits.count}`
      );
    }
  } catch (err: any) {
    logger.warn(`Periodic cleanup warning: ${err.message}`);
  }
}

async function startWorker() {
  logger.log('Starting Optimized Transactional Outbox & Maintenance Worker...');

  try {
    await prisma.$connect();
    await redis.connect();
    logger.log('Prisma and Redis connected successfully');
  } catch (err: any) {
    logger.error(`Worker initial connection failed: ${err.message}`);
  }

  let idleDelayMs = 1000;

  while (isRunning) {
    const processedCount = await processOutboxBatch();
    const scheduledCount = await processDueScheduledMessages();
    const reminderCount = await processDueEventReminders();
    await runPeriodicCleanup();

    if (processedCount > 0 || scheduledCount > 0 || reminderCount > 0) {
      idleDelayMs = 100;
    } else {
      // Adaptive idle backoff (1s -> 2s -> 5s) to eliminate unnecessary DB polling load
      idleDelayMs = Math.min(idleDelayMs < 1000 ? 1000 : idleDelayMs * 2, 5000);
    }
    await new Promise((resolve) => setTimeout(resolve, idleDelayMs));
  }

  logger.log('Worker loop stopped. Cleaning up connections...');
  await prisma.$disconnect();
  await redis.quit();
  process.exit(0);
}

process.on('SIGINT', () => {
  logger.log('Received SIGINT. Shutting down worker gracefully...');
  isRunning = false;
});

process.on('SIGTERM', () => {
  logger.log('Received SIGTERM. Shutting down worker gracefully...');
  isRunning = false;
});

startWorker().catch((err) => {
  logger.error(`Fatal error in outbox worker: ${err.message}`);
  process.exit(1);
});
