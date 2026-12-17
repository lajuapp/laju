import {
  Injectable,
  NotFoundException,
  ForbiddenException,
  BadRequestException,
  Logger,
  Optional
} from '@nestjs/common';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { GotifyService } from '../../infrastructure/gotify/gotify.service';
import { SeaweedFsService } from '../../infrastructure/seaweedfs/seaweedfs.service';
import { withPersonalConvLock } from '../../common/utils/pair-lock';
import { SendMessageDto } from './dto/message.dto';

@Injectable()
export class MessagingService {
  private readonly logger = new Logger(MessagingService.name);
  // Short-lived bounded in-memory caches to avoid redundant DB lookups on every single sent message
  private readonly deviceCache = new Map<string, { deviceId: string; expiresAt: number }>();
  private readonly usernameCache = new Map<string, { username: string; expiresAt: number }>();
  private static readonly MAX_CACHE_ENTRIES = 5_000;

  constructor(
    private readonly prisma: PrismaService,
    @Optional() private readonly redisService?: RedisService,
    @Optional() private readonly gotifyService?: GotifyService,
    @Optional() private readonly seaweedFs?: SeaweedFsService
  ) {}

  private cacheDeviceId(cacheKey: string, deviceId: string) {
    if (this.deviceCache.size >= MessagingService.MAX_CACHE_ENTRIES) {
      const oldest = this.deviceCache.keys().next().value;
      if (oldest) this.deviceCache.delete(oldest);
    }
    this.deviceCache.set(cacheKey, { deviceId, expiresAt: Date.now() + 60_000 });
  }

  private async getSenderUsername(userId: string): Promise<string> {
    const now = Date.now();
    const cached = this.usernameCache.get(userId);
    if (cached && cached.expiresAt > now) {
      return cached.username;
    }
    const sender =
      typeof this.prisma?.user?.findUnique === 'function'
        ? await this.prisma.user.findUnique({
            where: { id: userId },
            select: { username: true }
          })
        : null;
    const username = sender?.username || 'Seseorang';
    if (this.usernameCache.size >= MessagingService.MAX_CACHE_ENTRIES) {
      const oldest = this.usernameCache.keys().next().value;
      if (oldest) this.usernameCache.delete(oldest);
    }
    this.usernameCache.set(userId, { username, expiresAt: now + 5 * 60_000 });
    return username;
  }

  private async getValidDeviceId(userId: string, requestedDeviceId?: string): Promise<string> {
    const cacheKey = `${userId}:${requestedDeviceId || ''}`;
    const cached = this.deviceCache.get(cacheKey);
    if (cached && cached.expiresAt > Date.now()) {
      return cached.deviceId;
    }

    if (requestedDeviceId) {
      try {
        const existing = await this.prisma?.device?.findFirst({
          where: { id: requestedDeviceId },
          select: { id: true, userId: true }
        });
        if (existing) {
          if (existing.userId !== userId) {
            await this.prisma?.device?.update({
              where: { id: existing.id },
              data: { userId, status: 'ACTIVE', lastSeenAt: new Date() }
            });
          }
          this.cacheDeviceId(cacheKey, existing.id);
          return existing.id;
        }
      } catch (_) {}
    }

    try {
      const anyActive = await this.prisma?.device?.findFirst({
        where: { userId, status: 'ACTIVE' },
        orderBy: { lastSeenAt: 'desc' },
        select: { id: true }
      });
      if (anyActive) {
        this.cacheDeviceId(cacheKey, anyActive.id);
        return anyActive.id;
      }
    } catch (_) {}

    try {
      const anyDevice = await this.prisma?.device?.findFirst({
        where: { userId },
        orderBy: { createdAt: 'desc' },
        select: { id: true }
      });
      if (anyDevice) {
        this.cacheDeviceId(cacheKey, anyDevice.id);
        return anyDevice.id;
      }
    } catch (_) {}

    try {
      if (this.prisma?.device?.create) {
        const newDevice = await this.prisma.device.create({
          data: {
            userId,
            deviceUuid: `dev-${userId.substring(0, 8)}-${Date.now()}`,
            name: 'Mobile Device',
            status: 'ACTIVE',
            lastSeenAt: new Date()
          }
        });
        return newDevice.id;
      }
    } catch (_) {}

    return requestedDeviceId || `dev-${userId.substring(0, 8)}`;
  }

  async sendMessage(
    userId: string,
    deviceId: string,
    conversationId: string,
    dto: SendMessageDto
  ) {
    let effectiveConversationId = conversationId;

    // 1. Verify user membership
    let member = await this.prisma.conversationMember.findFirst({
      where: { conversationId: effectiveConversationId, userId, leftAt: null }
    });

    if (!member && conversationId.startsWith('conv-')) {
      const targetIdentifier = conversationId.substring(5).trim();
      const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(targetIdentifier);
      const cleanUsername = targetIdentifier.startsWith('@') ? targetIdentifier.substring(1) : targetIdentifier;
      const digitsOnly = targetIdentifier.replace(/\D/g, '');

      let targetUser: any = null;
      if (isUuid) {
        try {
          targetUser = await this.prisma.user.findUnique({ where: { id: targetIdentifier } });
        } catch (_) {}
      }
      if (!targetUser) {
        targetUser = await this.prisma.user.findFirst({
          where: {
            OR: [
              { username: { equals: targetIdentifier, mode: 'insensitive' as const } },
              { username: { equals: cleanUsername, mode: 'insensitive' as const } },
              ...(targetIdentifier.includes('@') ? [{ email: { equals: targetIdentifier, mode: 'insensitive' as const } }] : []),
              ...(digitsOnly.length >= 6 ? [
                { phoneNumber: targetIdentifier },
                { phoneNumber: `+${digitsOnly}` },
                { phoneNumber: digitsOnly },
                { phoneNumber: { contains: digitsOnly } }
              ] : [])
            ]
          }
        });
      }

      if (targetUser && targetUser.id !== userId) {
        const otherUserId = targetUser.id;
        const resolvedConv = await withPersonalConvLock(
          this.redisService,
          userId,
          otherUserId,
          async () => {
            const existingConv = await this.prisma.conversation.findFirst({
              where: {
                type: 'PERSONAL',
                AND: [
                  { members: { some: { userId, leftAt: null } } },
                  { members: { some: { userId: otherUserId, leftAt: null } } }
                ]
              }
            });
            if (existingConv) {
              return existingConv;
            }
            return this.prisma.conversation.create({
              data: {
                type: 'PERSONAL',
                members: {
                  create: [
                    { userId, role: 'MEMBER' },
                    { userId: otherUserId, role: 'MEMBER' }
                  ]
                }
              }
            });
          }
        );

        effectiveConversationId = resolvedConv.id;
        member = await this.prisma.conversationMember.findFirst({
          where: { conversationId: effectiveConversationId, userId, leftAt: null }
        });
      }
    }

    if (!member) {
      throw new ForbiddenException('Not an active member of this conversation');
    }

    const activeDeviceId = await this.getValidDeviceId(userId, deviceId);

    // 2. Idempotency check on (sender_device_id, client_message_id)
    const existing = await this.prisma.message.findUnique({
      where: {
        senderDeviceId_clientMessageId: {
          senderDeviceId: activeDeviceId,
          clientMessageId: dto.clientMessageId
        }
      }
    });
    if (existing) {
      return existing;
    }

    // 3. Single PostgreSQL transaction writes: message + conversation event + conversation timestamp
    // (Realtime Redis fan-out & Gotify push are dispatched directly below, avoiding redundant outbox writes.)
    let createdMessage: any;
    try {
      createdMessage = await this.prisma.$transaction(async (tx) => {
        let expiresAt: Date | null = null;
        if (dto.expiresInSeconds && dto.expiresInSeconds > 0) {
          expiresAt = new Date(Date.now() + dto.expiresInSeconds * 1000);
        }

        const message = await tx.message.create({
          data: {
            conversationId: effectiveConversationId,
            senderUserId: userId,
            senderDeviceId: activeDeviceId,
            clientMessageId: dto.clientMessageId,
            ciphertext: dto.ciphertext,
            nonce: dto.nonce,
            messageType: dto.messageType || 'TEXT',
            state: 'SENT',
            expiresAt
          }
        });

        await tx.conversationEvent.create({
          data: {
            conversationId: effectiveConversationId,
            eventType: 'MESSAGE_CREATED',
            payload: JSON.stringify({
              messageId: message.id,
              sequence: message.sequence,
              senderUserId: userId,
              senderDeviceId: activeDeviceId,
              messageType: message.messageType,
              createdAt: message.createdAt
            })
          }
        });

        await tx.conversation.update({
          where: { id: effectiveConversationId },
          data: { updatedAt: new Date() }
        });

        return message;
      });
    } catch (err: any) {
      // Handle concurrent duplicate retry cleanly (Prisma unique constraint violation on (senderDeviceId, clientMessageId))
      if (err?.code === 'P2002') {
        const duplicate = await this.prisma.message.findUnique({
          where: {
            senderDeviceId_clientMessageId: {
              senderDeviceId: activeDeviceId,
              clientMessageId: dto.clientMessageId
            }
          }
        });
        if (duplicate) {
          return duplicate;
        }
      }
      throw err;
    }

    // Asynchronously dispatch high-priority push notification (killed-state wakeups)
    this.dispatchPushNotifications(userId, effectiveConversationId, createdMessage).catch((err) => {
      this.logger.warn(`Failed to dispatch push notification: ${err.message}`);
    });

    return createdMessage;
  }

  private async dispatchPushNotifications(
    senderUserId: string,
    conversationId: string,
    message: any
  ) {
    try {
      if (typeof this.prisma?.conversationMember?.findMany !== 'function') {
        return;
      }
      const [senderName, recipientMembers] = await Promise.all([
        this.getSenderUsername(senderUserId),
        this.prisma.conversationMember.findMany({
          where: {
            conversationId,
            userId: { not: senderUserId },
            leftAt: null
          },
          select: {
            userId: true,
            conversation: { select: { type: true } },
            user: {
              select: {
                devices: {
                  where: { status: 'ACTIVE' },
                  select: {
                    pushToken: true,
                    pushDevices: { select: { clientToken: true } }
                  }
                }
              }
            }
          }
        })
      ]);

      const messagePreview = message.messageType === 'TEXT'
        ? 'Pesan baru'
        : `Mengirim ${message.messageType.toLowerCase()}`;

      const isGroup = (recipientMembers[0] as any)?.conversation?.type === 'GROUP';

      const messagePayload = {
        type: 'NEW_MESSAGE',
        conversationId,
        isGroup,
        senderName,
        preview: messagePreview,
        messageId: message.id,
        message: {
          id: message.id,
          conversationId,
          senderUserId: message.senderUserId,
          senderDeviceId: message.senderDeviceId,
          ciphertext: message.ciphertext,
          nonce: message.nonce,
          messageType: message.messageType,
          state: message.state,
          createdAt: message.createdAt,
          sequence: message.sequence,
          senderUser: {
            id: senderUserId,
            username: senderName,
          }
        }
      };

      if (this.redisService) {
        try {
          const client = this.redisService.getClient();
          const strPayload = JSON.stringify(messagePayload);
          // Broadcast silent sync to sender (for other active sessions to sync message without showing a push notification alert)
          const senderSyncPayload = JSON.stringify({
            ...messagePayload,
            type: 'MESSAGE_SYNC',
            isSilent: true
          });
          client.publish(`user:${senderUserId}`, senderSyncPayload).catch(() => {});

          // Broadcast to all recipients
          for (const member of recipientMembers) {
            client.publish(`user:${member.userId}`, strPayload).catch(() => {});
          }
        } catch (_) {}
      }

      const uniquePushTokens = new Set<string>();
      for (const member of recipientMembers) {
        for (const device of member.user.devices) {
          if (device.pushDevices && device.pushDevices.length > 0) {
            for (const pd of device.pushDevices) {
              if (pd.clientToken) uniquePushTokens.add(pd.clientToken);
            }
          }
          if (device.pushToken) {
            uniquePushTokens.add(device.pushToken);
          }
        }
      }

      if (this.gotifyService && uniquePushTokens.size > 0) {
        const tokenList = Array.from(uniquePushTokens);
        const BATCH_SIZE = 10;
        for (let i = 0; i < tokenList.length; i += BATCH_SIZE) {
          const batch = tokenList.slice(i, i + BATCH_SIZE);
          await Promise.allSettled(
            batch.map((token) =>
              this.gotifyService!.sendPushNotification({
                targetToken: token,
                title: senderName,
                message: messagePreview,
                conversationId,
                priority: 6
              })
            )
          );
        }
      }
    } catch (err: any) {
      this.logger.warn(`dispatchPushNotifications error: ${err.message}`);
    }
  }

  async deleteForEveryone(userId: string, messageId: string) {
    const message = await this.prisma.message.findUnique({
      where: { id: messageId },
      include: { conversation: { include: { members: true } } }
    });

    if (!message) {
      throw new NotFoundException('Message not found');
    }

    const currentMember = message.conversation.members.find((m) => m.userId === userId && !m.leftAt);
    const isSender = message.senderUserId === userId;
    const isOwnerOrAdmin =
      currentMember && (currentMember.role === 'OWNER' || currentMember.role === 'ADMIN');

    if (!isSender && !isOwnerOrAdmin) {
      throw new ForbiddenException('Not authorized to delete this message');
    }

    const MAX_RECALL_AGE_MS = 30 * 60 * 1000; // 30 minutes
    const messageAgeMs = Date.now() - new Date(message.createdAt).getTime();
    if (!isOwnerOrAdmin && messageAgeMs > MAX_RECALL_AGE_MS) {
      throw new BadRequestException('Pesan hanya dapat ditarik dalam waktu 30 menit sejak dikirim');
    }

    const blobsToDelete: string[] = [];

    const result = await this.prisma.$transaction(async (tx) => {
      const updated = await tx.message.update({
        where: { id: messageId },
        data: {
          state: 'DELETED',
          ciphertext: '__DELETED_FOR_EVERYONE__',
          deletedAt: new Date()
        }
      });

      await tx.conversation.update({
        where: { id: message.conversationId },
        data: {
          updatedAt: new Date()
        }
      }).catch(() => {});

      // Collect SeaweedFS blob IDs to delete AFTER the transaction commits
      try {
        const attachments = await tx.attachment.findMany({
          where: { messageId },
          select: { blobId: true }
        });
        for (const att of attachments) {
          if (att.blobId) blobsToDelete.push(att.blobId);
        }
      } catch (_) {}

      await tx.attachment.deleteMany({
        where: { messageId }
      }).catch(() => {});

      const convEvent = await tx.conversationEvent.create({
        data: {
          conversationId: message.conversationId,
          eventType: 'MESSAGE_DELETED',
          payload: JSON.stringify({ messageId, deletedBy: userId })
        }
      });

      await tx.outboxEvent.create({
        data: {
          aggregateType: 'CONVERSATION',
          aggregateId: message.conversationId,
          eventType: 'MESSAGE_DELETED',
          payload: JSON.stringify({
            conversationId: message.conversationId,
            messageId,
            deletedBy: userId,
            eventId: convEvent.id
          }),
          status: 'PENDING'
        }
      });

      return updated;
    });

    if (this.seaweedFs && blobsToDelete.length > 0) {
      await Promise.allSettled(
        blobsToDelete.map((blobId) => this.seaweedFs!.deleteBlob(blobId))
      );
    }

    try {
      const activeMembers = message.conversation.members.filter((m) => !m.leftAt);
      const publisher = this.redisService?.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'MESSAGE_DELETED',
          conversationId: message.conversationId,
          messageId,
          deletedBy: userId,
          deletedAt: new Date().toISOString()
        });
        for (const member of activeMembers) {
          publisher.publish(`user:${member.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return result;
  }

  async editMessage(userId: string, messageId: string, ciphertext: string) {
    const message = await this.prisma.message.findUnique({
      where: { id: messageId },
      include: {
        conversation: {
          select: {
            members: {
              where: { leftAt: null },
              select: { userId: true }
            }
          }
        }
      }
    });

    if (!message) {
      throw new NotFoundException('Message not found');
    }

    if (message.senderUserId !== userId) {
      throw new ForbiddenException('Only the sender can edit this message');
    }

    const updated = await this.prisma.$transaction(async (tx) => {
      const msg = await tx.message.update({
        where: { id: messageId },
        data: {
          ciphertext
        }
      });

      await tx.conversationEvent.create({
        data: {
          conversationId: message.conversationId,
          eventType: 'MESSAGE_EDITED',
          payload: JSON.stringify({ messageId, editedBy: userId, ciphertext })
        }
      });

      return msg;
    });

    // Real-time broadcast directly to active conversation members on user:<id>
    try {
      const publisher = this.redisService?.getClient();
      const activeMembers = message.conversation?.members ?? [];
      if (publisher && activeMembers.length > 0) {
        const payload = JSON.stringify({
          type: 'MESSAGE_EDITED',
          conversationId: message.conversationId,
          messageId,
          ciphertext,
          editedBy: userId,
          editedAt: new Date().toISOString()
        });
        for (const m of activeMembers) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return updated;
  }

  async acknowledgeDelivery(userId: string, deviceId: string, messageId: string) {
    const msg = await this.prisma.message.findUnique({
      where: { id: messageId },
      select: { id: true, conversationId: true }
    });
    if (!msg) {
      return null;
    }

    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId: msg.conversationId, userId, leftAt: null },
      select: { id: true }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    return this.prisma.messageDelivery.upsert({
      where: {
        messageId_deviceId: { messageId, deviceId }
      },
      update: {
        status: 'DELIVERED',
        deliveredAt: new Date()
      },
      create: {
        messageId,
        deviceId,
        status: 'DELIVERED',
        deliveredAt: new Date()
      }
    });
  }

  async markRead(userId: string, deviceId: string, messageId: string) {
    const msg = await this.prisma.message.findUnique({
      where: { id: messageId },
      select: { id: true, conversationId: true, state: true, senderUserId: true }
    });
    if (!msg) {
      return null;
    }

    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId: msg.conversationId, userId, leftAt: null },
      select: { id: true }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const delivery = await this.prisma.messageDelivery.upsert({
      where: {
        messageId_deviceId: { messageId, deviceId }
      },
      update: {
        status: 'READ',
        readAt: new Date()
      },
      create: {
        messageId,
        deviceId,
        status: 'READ',
        deliveredAt: new Date(),
        readAt: new Date()
      }
    });

    if (msg.state !== 'DELETED') {
      await this.prisma.message.update({
        where: { id: messageId },
        data: { state: 'READ' }
      }).catch(() => {});
    }

    // Real-time read receipt notification to sender
    try {
      const publisher = this.redisService?.getClient();
      if (publisher && msg.senderUserId) {
        const payload = JSON.stringify({
          type: 'MESSAGE_READ',
          conversationId: msg.conversationId,
          messageId,
          readAt: new Date().toISOString()
        });
        publisher.publish(`user:${msg.senderUserId}`, payload).catch(() => {});
      }
    } catch (_) {}

    return delivery;
  }

  async markReadBatch(
    userId: string,
    deviceId: string,
    conversationId: string,
    messageIds: string[]
  ) {
    const cleanIds = Array.from(
      new Set((messageIds || []).filter((id) => typeof id === 'string' && id.trim().length > 0))
    ).slice(0, 100);
    if (cleanIds.length === 0) {
      return { updatedCount: 0 };
    }

    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null },
      select: { id: true }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const targetMessages = await this.prisma.message.findMany({
      where: {
        id: { in: cleanIds },
        conversationId,
        senderUserId: { not: userId },
        state: { not: 'DELETED' }
      },
      select: { id: true, senderUserId: true }
    });
    if (targetMessages.length === 0) {
      return { updatedCount: 0 };
    }

    const targetIds = targetMessages.map((m) => m.id);
    const now = new Date();
    const activeDeviceId = await this.getValidDeviceId(userId, deviceId);

    // Batch-upsert delivery records + mark messages READ in 3 constant-time queries instead of 3*N
    if (typeof this.prisma.messageDelivery?.createMany === 'function') {
      await this.prisma.messageDelivery
        .createMany({
          data: targetIds.map((messageId) => ({
            messageId,
            deviceId: activeDeviceId,
            status: 'READ' as const,
            deliveredAt: now,
            readAt: now
          })),
          skipDuplicates: true
        })
        .catch(() => {});
    }

    await Promise.all([
      this.prisma.messageDelivery
        .updateMany({
          where: {
            deviceId: activeDeviceId,
            messageId: { in: targetIds },
            status: { not: 'READ' }
          },
          data: { status: 'READ', readAt: now }
        })
        .catch(() => {}),
      this.prisma.message
        .updateMany({
          where: {
            id: { in: targetIds },
            state: { notIn: ['READ', 'DELETED'] }
          },
          data: { state: 'READ' }
        })
        .catch(() => {})
    ]);

    // Broadcast MESSAGE_READ receipts using a single Redis pipeline
    try {
      const publisher = this.redisService?.getClient();
      if (publisher) {
        const readAtIso = now.toISOString();
        const pipe = typeof (publisher as any).pipeline === 'function' ? (publisher as any).pipeline() : null;
        for (const msg of targetMessages) {
          if (!msg.senderUserId) continue;
          const payload = JSON.stringify({
            type: 'MESSAGE_READ',
            conversationId,
            messageId: msg.id,
            readAt: readAtIso
          });
          if (pipe) {
            pipe.publish(`user:${msg.senderUserId}`, payload);
          } else {
            publisher.publish(`user:${msg.senderUserId}`, payload).catch(() => {});
          }
        }
        if (pipe) {
          await pipe.exec().catch(() => {});
        }
      }
    } catch (_) {}

    return { updatedCount: targetIds.length };
  }

  async addReaction(userId: string, messageId: string, emoji: string) {
    const message = await this.prisma.message.findUnique({
      where: { id: messageId },
      select: {
        id: true,
        conversationId: true,
        conversation: {
          select: {
            members: {
              where: { leftAt: null },
              select: { userId: true }
            }
          }
        }
      }
    });
    if (!message) {
      throw new NotFoundException('Message not found');
    }

    const activeMembers = message.conversation?.members ?? [];
    if (!activeMembers.some((m) => m.userId === userId)) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const reaction = await this.prisma.messageReaction.upsert({
      where: {
        messageId_userId_emoji: {
          messageId,
          userId,
          emoji
        }
      },
      update: {},
      create: {
        messageId,
        userId,
        emoji
      }
    });

    // Broadcast reaction event in real-time to all active conversation members
    try {
      const publisher = this.redisService?.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'MESSAGE_REACTION',
          conversationId: message.conversationId,
          messageId,
          userId,
          emoji,
          action: 'ADD'
        });
        for (const m of activeMembers) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return reaction;
  }

  async removeReaction(userId: string, messageId: string, emoji: string) {
    const message = await this.prisma.message.findUnique({
      where: { id: messageId },
      select: {
        id: true,
        conversationId: true,
        conversation: {
          select: {
            members: {
              where: { leftAt: null },
              select: { userId: true }
            }
          }
        }
      }
    });
    if (!message) {
      throw new NotFoundException('Message not found');
    }

    const activeMembers = message.conversation?.members ?? [];
    if (!activeMembers.some((m) => m.userId === userId)) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const result = await this.prisma.messageReaction.deleteMany({
      where: {
        messageId,
        userId,
        emoji
      }
    });

    // Broadcast reaction removal in real-time to all active conversation members
    try {
      const publisher = this.redisService?.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'MESSAGE_REACTION',
          conversationId: message.conversationId,
          messageId,
          userId,
          emoji,
          action: 'REMOVE'
        });
        for (const m of activeMembers) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return result;
  }
}

