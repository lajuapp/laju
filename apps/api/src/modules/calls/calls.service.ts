import {
  Injectable,
  NotFoundException,
  ForbiddenException,
  BadRequestException,
  ConflictException,
  Optional,
  Logger,
  OnModuleInit,
  OnModuleDestroy
} from '@nestjs/common';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { GotifyService } from '../../infrastructure/gotify/gotify.service';
import { CallSignalingGateway } from './calls.gateway';

const CALL_BUFFER_TTL_MS = 2 * 60 * 1000; // 2 minutes idle TTL
const MAX_ACTIVE_CALL_BUFFERS = 200;
const MAX_MEDIA_CHUNK_CHARS = 512 * 1024; // 512 KB cap per chunk/frame

@Injectable()
export class CallsService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(CallsService.name);
  // Bounded in-memory real-time media exchange with automatic stale-call eviction
  private audioBuffers = new Map<string, Map<string, string[]>>(); // callId -> (userId -> chunks[])
  private videoFrames = new Map<string, Map<string, { frame: string; updatedAt: number }>>(); // callId -> (userId -> frame)
  private callParticipantsCache = new Map<string, Set<string>>(); // callId -> Set<userId>
  private callLastActivityAt = new Map<string, number>(); // callId -> epoch ms
  private cleanupInterval?: NodeJS.Timeout;

  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService,
    @Optional() private readonly gotifyService?: GotifyService,
    @Optional() private readonly callGateway?: CallSignalingGateway
  ) {}

  onModuleInit() {
    this.cleanupInterval = setInterval(() => {
      this.sweepStaleCallBuffers();
    }, 60_000);
    if (typeof (this.cleanupInterval as any).unref === 'function') {
      (this.cleanupInterval as any).unref();
    }
  }

  onModuleDestroy() {
    if (this.cleanupInterval) {
      clearInterval(this.cleanupInterval);
      this.cleanupInterval = undefined;
    }
    this.audioBuffers.clear();
    this.videoFrames.clear();
    this.callParticipantsCache.clear();
    this.callLastActivityAt.clear();
  }

  private touchCallActivity(callId: string) {
    this.callLastActivityAt.set(callId, Date.now());
    if (this.callLastActivityAt.size > MAX_ACTIVE_CALL_BUFFERS) {
      this.sweepStaleCallBuffers();
      while (this.callLastActivityAt.size > MAX_ACTIVE_CALL_BUFFERS) {
        const oldestCallId = this.callLastActivityAt.keys().next().value;
        if (!oldestCallId) break;
        this.evictCallBuffers(oldestCallId);
      }
    }
  }

  private evictCallBuffers(callId: string) {
    this.audioBuffers.delete(callId);
    this.videoFrames.delete(callId);
    this.callParticipantsCache.delete(callId);
    this.callLastActivityAt.delete(callId);
  }

  private sweepStaleCallBuffers() {
    const cutoff = Date.now() - CALL_BUFFER_TTL_MS;
    for (const [callId, lastAt] of this.callLastActivityAt.entries()) {
      if (lastAt < cutoff) {
        this.evictCallBuffers(callId);
      }
    }
  }

  async createCall(callerUserId: string, callerDeviceId: string, calleeUserId: string, isVideo?: boolean) {
    if (!calleeUserId || typeof calleeUserId !== 'string' || calleeUserId.startsWith('conv-') || calleeUserId.startsWith('grp-') || calleeUserId === 'm-you') {
      throw new BadRequestException('ID kontak tujuan panggilan tidak valid');
    }

    return this.prisma.$transaction(async (tx) => {
      // Find target callee user by ID, username, email, phoneNumber
      const cleanUsername = calleeUserId.startsWith('@') ? calleeUserId.substring(1) : calleeUserId;
      const digitsOnly = calleeUserId.replace(/\D/g, '');

      const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(calleeUserId);
      const targetUser = await tx.user.findFirst({
        where: {
          OR: [
            ...(isUuid ? [{ id: calleeUserId }] : []),
            { username: { equals: calleeUserId, mode: 'insensitive' } },
            { username: { equals: cleanUsername, mode: 'insensitive' } },
            { email: { equals: calleeUserId, mode: 'insensitive' } },
            { phoneNumber: calleeUserId },
            ...(digitsOnly.length >= 6 ? [
              { phoneNumber: `+${digitsOnly}` },
              { phoneNumber: digitsOnly },
              { phoneNumber: { contains: digitsOnly } }
            ] : [])
          ]
        }
      });

      if (!targetUser) {
        throw new NotFoundException(`Kontak tujuan panggilan "${calleeUserId}" tidak ditemukan di sistem LAJU`);
      }

      if (targetUser.id === callerUserId) {
        throw new BadRequestException('Tidak dapat melakukan panggilan ke akun sendiri');
      }

      const resolvedCalleeUserId = targetUser.id;

      const ringingCutoff = new Date(Date.now() - 65 * 1000);
      const connectedCutoff = new Date(Date.now() - 3600 * 1000);

      // Auto-expire any stale unanswered INITIATED calls older than 65s
      await tx.call.updateMany({
        where: {
          state: 'INITIATED',
          startedAt: { lt: ringingCutoff },
          participants: {
            some: { userId: { in: [resolvedCalleeUserId, callerUserId] } }
          }
        },
        data: { state: 'ENDED', endedAt: new Date() }
      });

      // 1. Check if callee is currently in an active or ringing call (Busy)
      const calleeActiveCall = await tx.callParticipant.findFirst({
        where: {
          userId: resolvedCalleeUserId,
          OR: [
            {
              state: 'CONNECTED',
              call: { state: 'CONNECTED', startedAt: { gte: connectedCutoff } }
            },
            {
              state: 'RINGING',
              call: { state: 'INITIATED', startedAt: { gte: ringingCutoff } }
            }
          ]
        }
      });

      if (calleeActiveCall) {
        throw new ConflictException('Pengguna sedang dalam panggilan lain (Sibuk)');
      }

      // 1b. Enforce block status between caller and callee
      const blockExists = await (tx as any).blockedUser?.findFirst?.({
        where: {
          OR: [
            { blockerId: callerUserId, blockedId: resolvedCalleeUserId },
            { blockerId: resolvedCalleeUserId, blockedId: callerUserId }
          ]
        },
        select: { id: true }
      }).catch(() => null);
      if (blockExists) {
        throw new ForbiddenException('Tidak dapat memanggil kontak yang diblokir');
      }

      // 2. Check if caller is already in another call
      const callerActiveCall = await tx.callParticipant.findFirst({
        where: {
          userId: callerUserId,
          OR: [
            {
              state: 'CONNECTED',
              call: { state: 'CONNECTED', startedAt: { gte: connectedCutoff } }
            },
            {
              state: 'RINGING',
              call: { state: 'INITIATED', startedAt: { gte: ringingCutoff } }
            }
          ]
        }
      });

      if (callerActiveCall) {
        throw new ConflictException('Anda sedang dalam panggilan lain');
      }

      const call = await tx.call.create({
        data: {
          initiatorId: callerUserId,
          state: 'INITIATED'
        }
      });

      // Ensure caller device ID is safe and valid
      let safeCallerDeviceId = callerDeviceId;
      if (!safeCallerDeviceId) {
        const callerDevice = await tx.device.findFirst({
          where: { userId: callerUserId, status: 'ACTIVE' },
          orderBy: { lastSeenAt: 'desc' }
        });
        safeCallerDeviceId = callerDevice?.id || `dev-${callerUserId.substring(0, 8)}`;
      }

      await tx.callParticipant.create({
        data: {
          callId: call.id,
          userId: callerUserId,
          deviceId: safeCallerDeviceId,
          state: 'CONNECTED',
          joinedAt: new Date()
        }
      });

      // Find callee device
      const calleeDevice = await tx.device.findFirst({
        where: { userId: resolvedCalleeUserId },
        orderBy: { lastSeenAt: 'desc' }
      });

      let safeCalleeDeviceId = calleeDevice?.id || `dev-${resolvedCalleeUserId.substring(0, 8)}`;
      // Prevent unique constraint collision if both users share same device in test environment
      if (safeCalleeDeviceId === safeCallerDeviceId) {
        safeCalleeDeviceId = `${safeCalleeDeviceId}-callee`;
      }

      // ALWAYS create callParticipant with state 'RINGING' for callee so incoming call query succeeds
      await tx.callParticipant.create({
        data: {
          callId: call.id,
          userId: resolvedCalleeUserId,
          deviceId: safeCalleeDeviceId,
          state: 'RINGING',
          joinedAt: new Date()
        }
      });

      // Find or create personal conversation between caller and callee
      let conv = await tx.conversation.findFirst({
        where: {
          type: 'PERSONAL',
          AND: [
            { members: { some: { userId: callerUserId, leftAt: null } } },
            { members: { some: { userId: resolvedCalleeUserId, leftAt: null } } }
          ]
        }
      });

      if (!conv) {
        conv = await tx.conversation.create({
          data: {
            type: 'PERSONAL'
          }
        });
        await tx.conversationMember.createMany({
          data: [
            { conversationId: conv.id, userId: callerUserId, role: 'MEMBER' },
            { conversationId: conv.id, userId: resolvedCalleeUserId, role: 'MEMBER' }
          ]
        });
      }

      // Store call metadata (e.g. isVideo, conversationId, participants) in Redis
      await this.redis.set(
        `call:${call.id}:meta`,
        JSON.stringify({
          isVideo: !!isVideo,
          conversationId: conv.id,
          callerUserId,
          calleeUserId: resolvedCalleeUserId,
          safeCallerDeviceId
        }),
        'EX',
        86400
      );

      const caller = await tx.user.findUnique({
        where: { id: callerUserId },
        select: { username: true }
      });

      const incomingPayload = {
        type: 'CALL_INCOMING',
        callId: call.id,
        conversationId: conv.id,
        initiatorId: callerUserId,
        initiatorName: caller?.username || 'Kontak',
        callerDeviceId: safeCallerDeviceId,
        isVideo: !!isVideo
      };

      const incomingStr = JSON.stringify(incomingPayload);
      await Promise.all([
        this.redis.publish(`user:${resolvedCalleeUserId}`, incomingStr).catch(() => {}),
        this.redis.publish(`call:user:${resolvedCalleeUserId}`, incomingStr).catch(() => {}),
      ]);

      // Trigger high-priority push notification across all registered tokens for callee
      if (this.gotifyService) {
        const calleeDevices = await tx.device.findMany({
          where: { userId: resolvedCalleeUserId, status: 'ACTIVE' },
          include: { pushDevices: true }
        });
        const pushTokens: string[] = [];
        for (const d of calleeDevices) {
          if (d.pushToken && !pushTokens.includes(d.pushToken)) pushTokens.push(d.pushToken);
          if (d.pushDevices) {
            for (const pd of d.pushDevices) {
              if (pd.clientToken && !pushTokens.includes(pd.clientToken)) {
                pushTokens.push(pd.clientToken);
              }
            }
          }
        }

        for (const tok of pushTokens) {
          this.gotifyService.sendPushNotification({
            targetToken: tok,
            title: `Panggilan Masuk dari ${caller?.username || 'Kontak'}`,
            message: isVideo ? 'Panggilan Video Masuk' : 'Panggilan Suara Masuk',
            conversationId: conv.id,
            priority: 8,
            callData: {
              callId: call.id,
              callerName: caller?.username || 'Kontak',
              isVideo: !!isVideo,
              isGroup: false,
              conversationId: conv.id,
            }
          }).catch(() => {});
        }
      }

      this.scheduleRingingTimeout(call.id, callerUserId);

      return call;
    });
  }

  private scheduleRingingTimeout(callId: string, initiatorId: string) {
    const timer = setTimeout(async () => {
      try {
        const current = await this.prisma.call.findUnique({
          where: { id: callId },
          select: { id: true, state: true }
        });
        if (current && current.state === 'INITIATED') {
          await this.endCall(initiatorId, callId);
        }
      } catch (_) {}
    }, 60000);
    if (typeof (timer as any).unref === 'function') {
      (timer as any).unref();
    }
  }

  async createGroupCall(
    callerUserId: string,
    callerDeviceId: string,
    conversationId?: string,
    isVideo?: boolean,
    participantUserIds?: string[],
    customGroupName?: string
  ) {
    let otherMembers: Array<{ userId: string; user: { id: string; username: string; devices: any[] } }> = [];
    let groupName = customGroupName || 'Panggilan Grup';
    const effectiveConvId = conversationId?.trim() || '';

    if (effectiveConvId) {
      const conversation = await this.prisma.conversation.findUnique({
        where: { id: effectiveConvId },
        include: {
          members: {
            where: { leftAt: null },
            include: {
              user: {
                include: {
                  devices: {
                    where: { status: 'ACTIVE' },
                    orderBy: { lastSeenAt: 'desc' },
                    include: { pushDevices: true }
                  }
                }
              }
            }
          }
        }
      });

      if (!conversation) {
        throw new NotFoundException('Grup tidak ditemukan');
      }

      const isMember = conversation.members.some((m) => m.userId === callerUserId);
      if (!isMember) {
        throw new ForbiddenException('Bukan anggota dari grup ini');
      }

      otherMembers = conversation.members.filter((m) => m.userId !== callerUserId) as any;
      groupName = conversation.title || groupName;
    } else if (Array.isArray(participantUserIds) && participantUserIds.length > 0) {
      const cleaned = Array.from(new Set(participantUserIds.map((s) => s.trim()).filter(Boolean)));
      const users = await this.prisma.user.findMany({
        where: {
          AND: [
            { id: { not: callerUserId } },
            {
              OR: [
                { id: { in: cleaned } },
                { username: { in: cleaned, mode: 'insensitive' } }
              ]
            }
          ]
        },
        include: {
          devices: {
            where: { status: 'ACTIVE' },
            orderBy: { lastSeenAt: 'desc' },
            include: { pushDevices: true }
          }
        }
      });
      if (users.length === 0) {
        throw new BadRequestException('Tidak ada peserta valid untuk panggilan grup');
      }
      otherMembers = users.map((u) => ({ userId: u.id, user: u as any }));
    } else {
      throw new BadRequestException('ID percakapan grup atau daftar peserta harus diisi');
    }

    const caller = await this.prisma.user.findUnique({
      where: { id: callerUserId },
      select: { username: true }
    });

    return this.prisma.$transaction(async (tx) => {
      const call = await tx.call.create({
        data: {
          initiatorId: callerUserId,
          state: 'INITIATED'
        }
      });

      let safeCallerDeviceId = callerDeviceId;
      if (!safeCallerDeviceId) {
        const callerDevice = await tx.device.findFirst({
          where: { userId: callerUserId, status: 'ACTIVE' },
          orderBy: { lastSeenAt: 'desc' }
        });
        safeCallerDeviceId = callerDevice?.id || `dev-${callerUserId.substring(0, 8)}`;
      }

      await tx.callParticipant.create({
        data: {
          callId: call.id,
          userId: callerUserId,
          deviceId: safeCallerDeviceId,
          state: 'CONNECTED',
          joinedAt: new Date()
        }
      });

      for (const member of otherMembers) {
        const memberDevice = member.user.devices[0];
        let safeMemberDeviceId = memberDevice?.id || `dev-${member.userId.substring(0, 8)}`;
        if (safeMemberDeviceId === safeCallerDeviceId) {
          safeMemberDeviceId = `${safeMemberDeviceId}-${member.userId.substring(0, 4)}`;
        }

        try {
          await tx.callParticipant.create({
            data: {
              callId: call.id,
              userId: member.userId,
              deviceId: safeMemberDeviceId,
              state: 'RINGING',
              joinedAt: new Date()
            }
          });
        } catch (_) {}
      }

      await this.redis.set(
        `call:${call.id}:meta`,
        JSON.stringify({
          isVideo: !!isVideo,
          isGroup: true,
          conversationId: effectiveConvId || null,
          groupName,
          callerUserId,
          safeCallerDeviceId
        }),
        'EX',
        3600
      );

      const incomingPayload = {
        type: 'CALL_INCOMING',
        callId: call.id,
        conversationId: effectiveConvId || '',
        groupName,
        isGroup: true,
        initiatorId: callerUserId,
        initiatorName: caller?.username || 'Kontak',
        callerDeviceId: safeCallerDeviceId,
        isVideo: !!isVideo
      };

      const incomingStr = JSON.stringify(incomingPayload);
      for (const member of otherMembers) {
        await Promise.all([
          this.redis.publish(`user:${member.userId}`, incomingStr).catch(() => {}),
          this.redis.publish(`call:user:${member.userId}`, incomingStr).catch(() => {}),
        ]);

        if (this.gotifyService) {
          const memberTokens = new Set<string>();
          for (const d of (member.user.devices || []) as any[]) {
            if (d.pushToken) memberTokens.add(d.pushToken);
            if (Array.isArray(d.pushDevices)) {
              for (const pd of d.pushDevices) {
                if (pd.clientToken) memberTokens.add(pd.clientToken);
              }
            }
          }
          const tokensToSend = memberTokens.size > 0 ? Array.from(memberTokens) : [undefined];
          for (const tok of tokensToSend) {
            this.gotifyService.sendPushNotification({
              targetToken: tok,
              title: `${groupName}: Panggilan Masuk dari ${caller?.username || 'Kontak'}`,
              message: isVideo ? 'Panggilan Video Grup Masuk' : 'Panggilan Suara Grup Masuk',
              conversationId: call.id,
              priority: 8,
              callData: {
                callId: call.id,
                callerName: `${groupName} (${caller?.username || 'Kontak'})`,
                isVideo: !!isVideo,
                isGroup: true,
                groupName,
                conversationId: effectiveConvId || call.id,
              }
            }).catch(() => {});
          }
        }
      }

      this.scheduleRingingTimeout(call.id, callerUserId);

      return {
        ...call,
        conversationId: effectiveConvId || null,
        groupName,
        isGroup: true,
        isVideo: !!isVideo
      };
    });
  }

  async inviteParticipant(callerUserId: string, callId: string, targetUserIdOrUsername: string) {
    const call = await this.prisma.call.findUnique({
      where: { id: callId },
      include: { participants: true }
    });
    if (!call || call.state === 'ENDED' || call.state === 'REJECTED') {
      throw new BadRequestException('Panggilan sudah berakhir');
    }
    const callerPart = call.participants.find((p) => p.userId === callerUserId);
    if (!callerPart) {
      throw new ForbiddenException('Anda bukan peserta panggilan ini');
    }

    const target = await this.prisma.user.findFirst({
      where: {
        OR: [
          { id: targetUserIdOrUsername },
          { username: { equals: targetUserIdOrUsername, mode: 'insensitive' } }
        ]
      },
      include: {
        devices: { where: { status: 'ACTIVE' }, orderBy: { lastSeenAt: 'desc' }, include: { pushDevices: true } }
      }
    });
    if (!target) {
      throw new NotFoundException('Kontak tidak ditemukan');
    }

    const existing = call.participants.find((p) => p.userId === target.id);
    if (existing) {
      await this.prisma.callParticipant.update({
        where: { id: existing.id },
        data: { state: 'RINGING', leftAt: null, joinedAt: new Date() }
      });
    } else {
      const devId = target.devices[0]?.id || `dev-${target.id.substring(0, 8)}-${Date.now().toString(36)}`;
      await this.prisma.callParticipant.create({
        data: {
          callId,
          userId: target.id,
          deviceId: devId,
          state: 'RINGING',
          joinedAt: new Date()
        }
      });
    }

    let meta: any = {};
    try {
      const metaStr = await this.redis.get(`call:${callId}:meta`);
      if (metaStr) meta = JSON.parse(metaStr);
    } catch (_) {}

    const inviter = await this.prisma.user.findUnique({
      where: { id: callerUserId },
      select: { username: true }
    });

    const incomingPayload = {
      type: 'CALL_INCOMING',
      callId,
      conversationId: meta.conversationId || '',
      groupName: meta.groupName || 'Panggilan Grup',
      isGroup: true,
      initiatorId: callerUserId,
      initiatorName: inviter?.username || 'Kontak',
      isVideo: !!meta.isVideo
    };
    const incomingStr = JSON.stringify(incomingPayload);
    await Promise.all([
      this.redis.publish(`user:${target.id}`, incomingStr).catch(() => {}),
      this.redis.publish(`call:user:${target.id}`, incomingStr).catch(() => {})
    ]);

    if (this.gotifyService) {
      const targetTokens = new Set<string>();
      for (const d of (target.devices || []) as any[]) {
        if (d.pushToken) targetTokens.add(d.pushToken);
        if (Array.isArray(d.pushDevices)) {
          for (const pd of d.pushDevices) {
            if (pd.clientToken) targetTokens.add(pd.clientToken);
          }
        }
      }
      const tokensToSend = targetTokens.size > 0 ? Array.from(targetTokens) : [undefined];
      for (const tok of tokensToSend) {
        this.gotifyService.sendPushNotification({
          targetToken: tok,
          title: `${meta.groupName || 'Panggilan Grup'}: Undangan dari ${inviter?.username || 'Kontak'}`,
          message: meta.isVideo ? 'Panggilan Video Grup Masuk' : 'Panggilan Suara Grup Masuk',
          conversationId: callId,
          priority: 8,
          callData: {
            callId,
            callerName: `${meta.groupName || 'Panggilan Grup'} (${inviter?.username || 'Kontak'})`,
            isVideo: !!meta.isVideo,
            isGroup: true,
            groupName: meta.groupName || 'Panggilan Grup',
            conversationId: meta.conversationId || callId,
          }
        }).catch(() => {});
      }
    }

    return {
      success: true,
      invitedUser: { id: target.id, username: target.username }
    };
  }

  async acceptCall(calleeUserId: string, calleeDeviceId: string, callId: string) {
    const participant = await this.prisma.callParticipant.findFirst({
      where: { callId, userId: calleeUserId }
    });
    if (!participant) {
      throw new ForbiddenException('Not a participant in this call');
    }

    let safeCalleeDeviceId = calleeDeviceId;
    if (!safeCalleeDeviceId) {
      const dev = await this.prisma.device.findFirst({
        where: { userId: calleeUserId, status: 'ACTIVE' },
        orderBy: { lastSeenAt: 'desc' }
      });
      safeCalleeDeviceId = dev?.id || participant.deviceId || `dev-${calleeUserId.substring(0, 8)}`;
    }

    // Check caller participant deviceId to prevent @@unique([callId, deviceId]) crash
    const callerPart = await this.prisma.callParticipant.findFirst({
      where: { callId, userId: { not: calleeUserId } }
    });
    if (callerPart && callerPart.deviceId === safeCalleeDeviceId) {
      safeCalleeDeviceId = `${safeCalleeDeviceId}-callee`;
    }

    // Atomic conditional state transition: never overwrite an already ENDED or REJECTED call back to CONNECTED
    const accepted = await this.prisma.$transaction(async (tx) => {
      const updated = await tx.call.updateMany({
        where: {
          id: callId,
          state: { in: ['INITIATED', 'RINGING', 'CONNECTED'] }
        },
        data: { state: 'CONNECTED' }
      });
      if (updated.count === 0) {
        return false;
      }
      await tx.callParticipant.update({
        where: { id: participant.id },
        data: { state: 'CONNECTED', joinedAt: new Date(), deviceId: safeCalleeDeviceId }
      });
      return true;
    });

    if (!accepted) {
      throw new ConflictException('Panggilan sudah berakhir atau dibatalkan');
    }

    const acceptedPayload = {
      type: 'CALL_ACCEPTED',
      callId,
      participantId: calleeUserId,
      deviceId: safeCalleeDeviceId
    };

    await this.redis.publish(`call:${callId}`, JSON.stringify(acceptedPayload));

    // Notify all call participants via WebSocket gateway
    this.callGateway?.notifyCallRoom(callId, acceptedPayload);

    // Also notify the initiator directly if known
    try {
      const call = await this.prisma.call.findUnique({ where: { id: callId } });
      if (call?.initiatorId) {
        this.callGateway?.notifyUser(call.initiatorId, acceptedPayload);
      }
    } catch (_) {}

    return { success: true };
  }

  async rejectCall(userId: string, callId: string) {
    const participant = await this.prisma.callParticipant.findFirst({
      where: { callId, userId },
      select: { id: true, userId: true }
    });
    if (!participant) {
      throw new ForbiddenException('Not a participant in this call');
    }

    const allParticipants =
      (await this.prisma.callParticipant.findMany({
        where: { callId },
        select: { id: true, userId: true, state: true, leftAt: true }
      })) || [];

    let isGroup = allParticipants.length > 2;
    try {
      const metaStr = await this.redis.get(`call:${callId}:meta`);
      if (metaStr) {
        const meta = JSON.parse(metaStr);
        if (meta.isGroup === true) isGroup = true;
      }
    } catch (_) {}

    if (isGroup) {
      // In a group call, rejecting only declines for this participant unless nobody else remains active/ringing
      await this.prisma.callParticipant.updateMany({
        where: { callId, userId, leftAt: null },
        data: { state: 'REJECTED', leftAt: new Date() }
      });

      const remaining = await this.prisma.callParticipant.findMany({
        where: {
          callId,
          userId: { not: userId },
          state: { in: ['INITIATED', 'RINGING', 'CONNECTED'] },
          leftAt: null
        }
      });

      // Notify room & caller that this participant declined
      const declPayload = JSON.stringify({
        type: 'CALL_PARTICIPANT_REJECTED',
        callId,
        userId
      });
      await this.redis.publish(`call:${callId}`, declPayload).catch(() => {});
      this.callGateway?.notifyCallRoom(callId, { type: 'CALL_PARTICIPANT_REJECTED', callId, userId });

      // Notify this rejecting user's own devices to clear incoming banner
      const selfClear = JSON.stringify({ type: 'CALL_REJECTED', callId, userId });
      await Promise.all([
        this.redis.publish(`call:user:${userId}`, selfClear).catch(() => {}),
        this.redis.publish(`user:${userId}`, selfClear).catch(() => {}),
      ]);

      // Only end the whole call if only 1 (or 0) participant (the initiator alone) remains with nobody else ringing/connected
      const callRecord = await this.prisma.call.findUnique({ where: { id: callId } });
      const othersBesidesInitiator = remaining.filter((p) => p.userId !== callRecord?.initiatorId);
      if (othersBesidesInitiator.length === 0) {
        await this.prisma.call.updateMany({
          where: { id: callId, state: { in: ['INITIATED', 'RINGING'] } },
          data: { state: 'REJECTED', endedAt: new Date() }
        });
        if (callRecord?.initiatorId) {
          await Promise.all([
            this.redis.publish(`call:user:${callRecord.initiatorId}`, selfClear).catch(() => {}),
            this.redis.publish(`user:${callRecord.initiatorId}`, selfClear).catch(() => {}),
          ]);
        }
      }
      return { success: true, isGroup: true };
    }

    // 1-on-1 call: atomic conditional state transition: only reject while INITIATED or RINGING
    const transitioned = await this.prisma.$transaction(async (tx) => {
      const updated = await tx.call.updateMany({
        where: {
          id: callId,
          state: { in: ['INITIATED', 'RINGING'] }
        },
        data: { state: 'REJECTED', endedAt: new Date() }
      });
      await tx.callParticipant.updateMany({
        where: { callId, userId, leftAt: null },
        data: { state: 'REJECTED', leftAt: new Date() }
      });
      return updated.count > 0;
    });

    if (!transitioned) {
      return { success: true, alreadyHandled: true };
    }

    const rejectedPayload = {
      type: 'CALL_REJECTED',
      callId,
      userId
    };

    const rejectedStr = JSON.stringify(rejectedPayload);
    await this.redis.publish(`call:${callId}`, rejectedStr).catch(() => {});

    try {
      await Promise.all(
        allParticipants.flatMap((p) => [
          this.redis.publish(`call:user:${p.userId}`, rejectedStr).catch(() => {}),
          this.redis.publish(`user:${p.userId}`, rejectedStr).catch(() => {}),
        ])
      );
    } catch (_) {}

    this.recordCallLogMessage(callId, 'REJECTED', 0).catch((err) => {
      this.logger.warn(`Failed to record rejected call log: ${err.message}`);
    });

    return { success: true };
  }

  async endCall(userId: string, callId: string) {
    const call = await this.prisma.call.findUnique({
      where: { id: callId },
      include: { participants: true }
    });

    if (!call || call.state === 'ENDED' || call.state === 'REJECTED') {
      return { success: true };
    }

    const isParticipant =
      call.initiatorId === userId || call.participants.some((p) => p.userId === userId);
    if (!isParticipant) {
      throw new ForbiddenException('Not a participant in this call');
    }

    const metaStr = await this.redis.get(`call:${callId}:meta`);
    const isGroup = metaStr?.includes('"isGroup":true');

    // If it's a group call and the leaving user is NOT the initiator,
    // and there are still other active/ringing participants, only leave this participant.
    if (isGroup && call.initiatorId !== userId) {
      const activeOthers = call.participants.filter(
        (p) => p.userId !== userId && (p.state === 'CONNECTED' || p.state === 'RINGING') && !p.leftAt
      );

      if (activeOthers.length > 0) {
        await this.prisma.callParticipant.updateMany({
          where: { callId, userId },
          data: { leftAt: new Date() }
        });

        const leftPayload = {
          type: 'PEER_LEFT',
          callId,
          userId
        };

        await this.redis.publish(`call:${callId}`, JSON.stringify(leftPayload));
        this.callGateway?.notifyCallRoom(callId, leftPayload);

        return { success: true };
      }
    }

    // Atomic conditional state transition: prevents double CALL_ENDED / duplicate call logs
    // when both caller and callee tap hang-up at the exact same millisecond.
    const transitioned = await this.prisma.$transaction(async (tx) => {
      const updated = await tx.call.updateMany({
        where: {
          id: callId,
          state: { notIn: ['ENDED', 'REJECTED'] }
        },
        data: { state: 'ENDED', endedAt: new Date() }
      });
      await tx.callParticipant.updateMany({
        where: { callId, userId, leftAt: null },
        data: { leftAt: new Date() }
      });
      return updated.count > 0;
    });

    if (!transitioned) {
      this.evictCallBuffers(callId);
      return { success: true, alreadyEnded: true };
    }

    const endedPayload = {
      type: 'CALL_ENDED',
      callId,
      userId
    };

    const endedStr = JSON.stringify(endedPayload);
    await this.redis.publish(`call:${callId}`, endedStr).catch(() => {});

    try {
      const participants = await this.prisma.callParticipant.findMany({
        where: { callId },
        select: { userId: true }
      });
      await Promise.all(
        participants.flatMap((p) => [
          this.redis.publish(`call:user:${p.userId}`, endedStr).catch(() => {}),
          this.redis.publish(`user:${p.userId}`, endedStr).catch(() => {}),
        ])
      );
    } catch (_) {}

    this.evictCallBuffers(callId);

    const calleeParticipant = call.participants.find((p) => p.userId !== call.initiatorId);
    const isMissed = !calleeParticipant || calleeParticipant.state === 'RINGING' || !calleeParticipant.joinedAt;
    const status = isMissed ? 'MISSED' : 'COMPLETED';
    const durationSeconds = isMissed
      ? 0
      : Math.max(0, Math.round((Date.now() - (calleeParticipant.joinedAt || call.startedAt).getTime()) / 1000));

    this.recordCallLogMessage(callId, status, durationSeconds).catch((err) => {
      this.logger.warn(`Failed to record call log: ${err.message}`);
    });

    return { success: true };
  }

  private async recordCallLogMessage(
    callId: string,
    status: 'COMPLETED' | 'MISSED' | 'REJECTED' | 'CANCELLED',
    durationSeconds: number
  ) {
    try {
      const metaStr = await this.redis.get(`call:${callId}:meta`);
      if (!metaStr) return;
      let meta: any = {};
      try {
        meta = JSON.parse(metaStr);
      } catch (_) {
        return;
      }

      const conversationId = meta.conversationId;
      const callerUserId = meta.callerUserId;
      const calleeUserId = meta.calleeUserId;
      const safeCallerDeviceId = meta.safeCallerDeviceId;
      const isVideo = !!meta.isVideo;

      if (!conversationId || !callerUserId) return;

      const caller = await this.prisma.user.findUnique({
        where: { id: callerUserId },
        select: { username: true }
      });
      const callerName = caller?.username || 'Kontak';

      // Find valid caller device
      let activeDeviceId = safeCallerDeviceId;
      const dev = await this.prisma.device.findFirst({
        where: { id: activeDeviceId }
      });
      if (!dev) {
        const anyDev = await this.prisma.device.findFirst({
          where: { userId: callerUserId, status: 'ACTIVE' },
          orderBy: { lastSeenAt: 'desc' }
        });
        if (anyDev) {
          activeDeviceId = anyDev.id;
        } else {
          return;
        }
      }

      const clientMessageId = `call-log-${callId}`;

      // Avoid duplicate log if already created
      const existing = await this.prisma.message.findFirst({
        where: { conversationId, clientMessageId }
      });
      if (existing) return;

      const callLogPayload = {
        type: 'call_log',
        callId,
        isVideo,
        status,
        durationSeconds,
        initiatorId: callerUserId,
        callerName
      };

      const ciphertext = JSON.stringify(callLogPayload);

      const createdMessage = await this.prisma.$transaction(async (tx) => {
        const message = await tx.message.create({
          data: {
            conversationId,
            senderUserId: callerUserId,
            senderDeviceId: activeDeviceId,
            clientMessageId,
            ciphertext,
            nonce: 'call-log',
            messageType: 'CONTROL',
            state: 'SENT'
          }
        });

        await tx.conversation.update({
          where: { id: conversationId },
          data: { updatedAt: new Date() }
        });

        await tx.conversationEvent.create({
          data: {
            conversationId,
            eventType: 'MESSAGE_CREATED',
            payload: JSON.stringify({
              messageId: message.id,
              sequence: message.sequence,
              senderUserId: callerUserId,
              senderDeviceId: activeDeviceId,
              messageType: message.messageType,
              createdAt: message.createdAt
            })
          }
        });

        return message;
      });

      const messagePreview = isVideo
        ? (status === 'MISSED' ? '📹 Panggilan video tak terjawab' : '📹 Panggilan video')
        : (status === 'MISSED' ? '📞 Panggilan suara tak terjawab' : '📞 Panggilan suara');

      const messageEventPayload = {
        type: 'NEW_MESSAGE',
        conversationId,
        senderName: callerName,
        preview: messagePreview,
        messageId: createdMessage.id,
        message: {
          id: createdMessage.id,
          conversationId,
          senderUserId: callerUserId,
          senderDeviceId: activeDeviceId,
          ciphertext,
          nonce: 'call-log',
          messageType: 'CONTROL',
          state: 'SENT',
          createdAt: createdMessage.createdAt,
          sequence: createdMessage.sequence,
          senderUser: {
            id: callerUserId,
            username: callerName
          }
        }
      };

      const strPayload = JSON.stringify(messageEventPayload);
      if (this.redis) {
        const client = this.redis.getClient();
        if (client) {
          // Send silent sync to caller, and full event to callee
          client.publish(`user:${callerUserId}`, JSON.stringify({ ...messageEventPayload, type: 'MESSAGE_SYNC', isSilent: true })).catch(() => {});
          if (calleeUserId) {
            client.publish(`user:${calleeUserId}`, strPayload).catch(() => {});
          }
        }
      }
    } catch (e: any) {
      this.logger.warn(`Failed to record call log message: ${e.message}`);
    }
  }

  async exchangeSignal(userId: string, deviceId: string, callId: string, signalData: any, clientIp?: string) {
    const participant = await this.prisma.callParticipant.findFirst({
      where: { callId, userId }
    });
    if (!participant) {
      throw new ForbiddenException('Not a participant in this call');
    }

    const payload = {
      type: 'CALL_SIGNAL',
      callId,
      fromUserId: userId,
      fromDeviceId: deviceId,
      clientIp: clientIp || null,
      signal: signalData,
      createdAt: Date.now()
    };

    try {
      const redisClient = this.redis.getClient();
      if (redisClient) {
        const sigKey = `call:${callId}:signals`;
        if (typeof redisClient.pipeline === 'function') {
          await redisClient
            .pipeline()
            .rpush(sigKey, JSON.stringify(payload))
            .ltrim(sigKey, -200, -1)
            .expire(sigKey, 3600)
            .exec();
        } else {
          await redisClient.rpush(sigKey, JSON.stringify(payload));
          await redisClient.ltrim?.(sigKey, -200, -1);
          await redisClient.expire(sigKey, 3600);
        }
      }
    } catch (_) {}

    await this.redis.publish(`call:${callId}`, JSON.stringify(payload));

    // Broadcast signal via WebSocket gateway to other participants (excluding sender)
    const targetUserId =
      typeof signalData?.targetUserId === 'string' && signalData.targetUserId.trim().length > 0
        ? signalData.targetUserId.trim()
        : (await this.getOtherParticipantId(callId, userId)) || undefined;
    this.callGateway?.dispatchSignalFromUser(callId, userId, payload, targetUserId);

    return { success: true };
  }

  async getSignals(userId: string, callId: string) {
    const participant = await this.prisma.callParticipant.findFirst({
      where: { callId, userId }
    });
    if (!participant) {
      throw new ForbiddenException('Not a participant in this call');
    }

    try {
      const redisClient = this.redis.getClient();
      if (redisClient) {
        const rawSignals = await redisClient.lrange(`call:${callId}:signals`, 0, -1);
        return rawSignals.map((s) => {
          try {
            return JSON.parse(s);
          } catch {
            return null;
          }
        }).filter(Boolean);
      }
    } catch (_) {}

    return [];
  }

  private async verifyParticipantCached(callId: string, userId: string): Promise<boolean> {
    let participants = this.callParticipantsCache.get(callId);
    if (!participants) {
      const parts = await this.prisma.callParticipant.findMany({
        where: { callId },
        select: { userId: true }
      });
      participants = new Set(parts.map((p) => p.userId));
      this.callParticipantsCache.set(callId, participants);
    }
    return participants.has(userId);
  }

  private async getOtherParticipantId(callId: string, userId: string): Promise<string | null> {
    let participants = this.callParticipantsCache.get(callId);
    if (!participants) {
      const parts = await this.prisma.callParticipant.findMany({
        where: { callId },
        select: { userId: true }
      });
      participants = new Set(parts.map((p) => p.userId));
      this.callParticipantsCache.set(callId, participants);
    }
    if (!participants.has(userId)) {
      return null;
    }
    for (const id of participants) {
      if (id !== userId) return id;
    }
    return null;
  }

  async pushAudioChunk(userId: string, callId: string, chunkBase64: string) {
    if (!chunkBase64 || chunkBase64.length > MAX_MEDIA_CHUNK_CHARS) {
      throw new BadRequestException('Ukuran audio chunk melebihi batas maksimum');
    }
    const isParticipant = await this.verifyParticipantCached(callId, userId);
    if (!isParticipant) {
      throw new ForbiddenException('Not a participant in this call');
    }
    this.touchCallActivity(callId);

    // Fast in-memory buffer (<1ms, zero DB latency)
    let callQueues = this.audioBuffers.get(callId);
    if (!callQueues) {
      callQueues = new Map();
      this.audioBuffers.set(callId, callQueues);
    }
    let userQueue = callQueues.get(userId);
    if (!userQueue) {
      userQueue = [];
      callQueues.set(userId, userQueue);
    }
    userQueue.push(chunkBase64);
    if (userQueue.length > 30) {
      userQueue.shift();
    }

    // Non-blocking Redis pipeline sync (1 roundtrip instead of 3 separate commands)
    try {
      const redisClient = this.redis.getClient();
      if (redisClient) {
        const key = `call:${callId}:audio:${userId}`;
        if (typeof redisClient.pipeline === 'function') {
          redisClient.pipeline().rpush(key, chunkBase64).ltrim(key, -30, -1).expire(key, 10).exec().catch(() => {});
        } else {
          redisClient.rpush(key, chunkBase64).catch(() => {});
          redisClient.ltrim(key, -30, -1).catch(() => {});
          redisClient.expire(key, 10).catch(() => {});
        }
      }
    } catch (_) {}

    return { success: true };
  }

  async getAudioChunks(userId: string, callId: string) {
    const isParticipant = await this.verifyParticipantCached(callId, userId);
    if (!isParticipant) {
      throw new ForbiddenException('Not a participant in this call');
    }
    const otherUserId = await this.getOtherParticipantId(callId, userId);
    if (!otherUserId) {
      return { chunks: [] };
    }

    // Return from in-memory queue first (instant, guaranteed)
    const callQueues = this.audioBuffers.get(callId);
    if (callQueues) {
      const otherQueue = callQueues.get(otherUserId);
      if (otherQueue && otherQueue.length > 0) {
        const chunks = [...otherQueue];
        otherQueue.length = 0; // drain
        return { chunks };
      }
    }

    // Redis fallback
    try {
      const redisClient = this.redis.getClient();
      if (redisClient) {
        const key = `call:${callId}:audio:${otherUserId}`;
        const chunks = await redisClient.lrange(key, 0, -1);
        if (chunks.length > 0) {
          await redisClient.del(key);
        }
        return { chunks };
      }
    } catch (_) {}

    return { chunks: [] };
  }

  async pushVideoFrame(userId: string, callId: string, frameBase64: string) {
    if (!frameBase64 || frameBase64.length > MAX_MEDIA_CHUNK_CHARS) {
      throw new BadRequestException('Ukuran video frame melebihi batas maksimum');
    }
    const isParticipant = await this.verifyParticipantCached(callId, userId);
    if (!isParticipant) {
      throw new ForbiddenException('Not a participant in this call');
    }
    this.touchCallActivity(callId);

    let callFrames = this.videoFrames.get(callId);
    if (!callFrames) {
      callFrames = new Map();
      this.videoFrames.set(callId, callFrames);
    }
    callFrames.set(userId, {
      frame: frameBase64,
      updatedAt: Date.now()
    });

    try {
      const redisClient = this.redis.getClient();
      if (redisClient) {
        const key = `call:${callId}:video:${userId}`;
        redisClient.set(key, frameBase64, 'EX', 6).catch(() => {});
      }
    } catch (_) {}

    return { success: true };
  }

  async getVideoFrame(userId: string, callId: string) {
    const isParticipant = await this.verifyParticipantCached(callId, userId);
    if (!isParticipant) {
      throw new ForbiddenException('Not a participant in this call');
    }
    const otherUserId = await this.getOtherParticipantId(callId, userId);
    if (!otherUserId) {
      return { frame: null };
    }

    const callFrames = this.videoFrames.get(callId);
    if (callFrames) {
      const data = callFrames.get(otherUserId);
      if (data && (Date.now() - data.updatedAt) < 6000) {
        return { frame: data.frame, timestamp: data.updatedAt };
      }
    }

    try {
      const redisClient = this.redis.getClient();
      if (redisClient) {
        const key = `call:${callId}:video:${otherUserId}`;
        const frame = await redisClient.get(key);
        if (frame) {
          return { frame };
        }
      }
    } catch (_) {}

    return { frame: null };
  }

  async syncMediaStream(userId: string, callId: string, data: { audioChunk?: string; videoFrame?: string }) {
    if (data.audioChunk) {
      await this.pushAudioChunk(userId, callId, data.audioChunk);
    }
    if (data.videoFrame) {
      await this.pushVideoFrame(userId, callId, data.videoFrame);
    }

    const audio = await this.getAudioChunks(userId, callId);
    const video = await this.getVideoFrame(userId, callId);

    return {
      audioChunks: audio.chunks,
      videoFrame: video.frame
    };
  }

  /**
   * Issues STUN + self-hosted coturn time-limited HMAC-SHA1 TURN credentials
   * (RFC 5389 / coturn REST API `use-auth-secret`) so calls never rely on public third-party TURN relays.
   */
  getIceServers(userId: string) {
    const iceServers: Array<Record<string, any>> = [
      { urls: 'stun:stun.l.google.com:19302' },
      { urls: 'stun:stun1.l.google.com:19302' },
      { urls: 'stun:stun2.l.google.com:19302' },
    ];

    const turnSecret = (process.env.TURN_SECRET || '').trim();
    const rawTurnUrls = (process.env.TURN_URLS || '').trim();
    const ttlSeconds = 12 * 3600; // 12 hours

    if (turnSecret && rawTurnUrls) {
      const turnUrls = rawTurnUrls
        .split(',')
        .map((u) => u.trim())
        .filter(Boolean);
      if (turnUrls.length > 0) {
        const expiry = Math.floor(Date.now() / 1000) + ttlSeconds;
        const username = `${expiry}:${userId}`;
        const credential = crypto
          .createHmac('sha1', turnSecret)
          .update(username)
          .digest('base64');
        iceServers.push({
          urls: turnUrls,
          username,
          credential,
        });
      }
    }

    return {
      iceServers,
      ttlSeconds,
      mode: turnSecret && rawTurnUrls ? 'self-hosted-coturn' : 'stun-only',
    };
  }

  async getIncomingCall(userId: string) {
    const ringingCutoff = new Date(Date.now() - 65 * 1000);

    // Auto-expire any stale unanswered calls targeting this user
    const staleParticipant = await this.prisma.callParticipant.findFirst({
      where: {
        userId,
        state: 'RINGING',
        call: {
          state: 'INITIATED',
          startedAt: { lt: ringingCutoff }
        }
      },
      include: { call: true }
    });
    if (staleParticipant) {
      await this.endCall(staleParticipant.call.initiatorId, staleParticipant.callId).catch(() => {});
    }

    const participant = await this.prisma.callParticipant.findFirst({
      where: {
        userId,
        state: 'RINGING',
        call: {
          state: { in: ['INITIATED', 'CONNECTED'] },
          startedAt: { gte: ringingCutoff }
        }
      },
      include: {
        call: true
      },
      orderBy: { joinedAt: 'desc' }
    });

    if (!participant) {
      return null;
    }

    const initiator = await this.prisma.user.findUnique({
      where: { id: participant.call.initiatorId },
      select: { id: true, username: true, phoneNumber: true }
    });

    let isVideo = false;
    let isGroup = false;
    let groupName: string | undefined;
    let conversationId: string | undefined;

    try {
      const meta = await this.redis.get(`call:${participant.callId}:meta`);
      if (meta) {
        const parsed = JSON.parse(meta);
        isVideo = !!parsed.isVideo;
        isGroup = !!parsed.isGroup;
        groupName = parsed.groupName;
        conversationId = parsed.conversationId;
      }
    } catch (_) {}

    return {
      callId: participant.callId,
      initiatorId: participant.call.initiatorId,
      initiatorName: initiator?.username || 'Kontak',
      initiatorPhone: initiator?.phoneNumber || null,
      isVideo,
      isGroup,
      groupName,
      conversationId,
      createdAt: participant.call.startedAt
    };
  }

  async getCallById(userId: string, callId: string) {
    const call = await this.prisma.call.findUnique({
      where: { id: callId },
      include: {
        participants: {
          include: {
            user: { select: { id: true, username: true, phoneNumber: true } }
          }
        }
      }
    });

    if (!call) {
      throw new NotFoundException('Call not found');
    }

    const isParticipant =
      call.initiatorId === userId || call.participants.some((p) => p.userId === userId);
    if (!isParticipant) {
      throw new ForbiddenException('Not authorized to access this call');
    }

    let isVideo = false;
    try {
      const meta = await this.redis.get(`call:${call.id}:meta`);
      if (meta) {
        const parsed = JSON.parse(meta);
        isVideo = !!parsed.isVideo;
      }
    } catch (_) {}

    return {
      id: call.id,
      initiatorId: call.initiatorId,
      state: call.state,
      startedAt: call.startedAt,
      endedAt: call.endedAt,
      isVideo,
      participants: call.participants.map((p) => ({
        id: p.id,
        userId: p.userId,
        username: p.user?.username,
        phoneNumber: p.user?.phoneNumber,
        state: p.state,
        joinedAt: p.joinedAt,
        leftAt: p.leftAt
      }))
    };
  }

  async getCallHistory(userId: string) {
    const calls = await this.prisma.call.findMany({
      where: {
        participants: {
          some: { userId }
        }
      },
      include: {
        participants: {
          include: {
            user: { select: { id: true, username: true, phoneNumber: true } }
          }
        }
      },
      orderBy: { startedAt: 'desc' },
      take: 50
    });

    if (calls.length === 0) {
      return [];
    }

    // Batch fetch all call:<id>:meta keys in a single Redis MGET instead of N individual gets
    const metaKeys = calls.map((c) => `call:${c.id}:meta`);
    let metaVals: (string | null)[] = [];
    try {
      if (typeof this.redis.mget === 'function') {
        metaVals = await this.redis.mget(metaKeys);
      } else {
        metaVals = await Promise.all(metaKeys.map((k) => this.redis.get(k).catch(() => null)));
      }
    } catch (_) {}

    // Batch fetch any missing contact user profiles in a single Prisma findMany (avoid N+1)
    const missingContactIds = new Set<string>();
    for (const call of calls) {
      const isInitiator = call.initiatorId === userId;
      if (isInitiator) {
        const other = call.participants.find((p) => p.userId !== userId);
        if (!other?.user && other?.userId) missingContactIds.add(other.userId);
      } else {
        const init = call.participants.find((p) => p.userId === call.initiatorId);
        if (!init?.user && call.initiatorId) missingContactIds.add(call.initiatorId);
      }
    }

    const missingUsersMap = new Map<string, { id: string; username: string; phoneNumber?: string | null }>();
    if (missingContactIds.size > 0) {
      const fetched = await this.prisma.user.findMany({
        where: { id: { in: Array.from(missingContactIds) } },
        select: { id: true, username: true, phoneNumber: true }
      });
      for (const u of fetched) {
        missingUsersMap.set(u.id, u);
      }
    }

    return calls.map((call, idx) => {
      let isVideo = false;
      let isGroup = false;
      let groupName: string | undefined;
      let conversationId: string | undefined;

      const meta = metaVals[idx];
      if (meta) {
        try {
          const parsed = JSON.parse(meta);
          isVideo = !!parsed.isVideo;
          isGroup = !!parsed.isGroup;
          groupName = parsed.groupName;
          conversationId = parsed.conversationId;
        } catch (_) {}
      }

      const isInitiator = call.initiatorId === userId;
      const otherParticipant = call.participants.find((p) => p.userId !== userId);

      let contactUser: { id: string; username: string; phoneNumber?: string | null } | null = null;
      if (isInitiator) {
        contactUser =
          otherParticipant?.user ||
          (otherParticipant?.userId ? missingUsersMap.get(otherParticipant.userId) || null : null);
      } else {
        contactUser =
          call.participants.find((p) => p.userId === call.initiatorId)?.user ||
          (call.initiatorId ? missingUsersMap.get(call.initiatorId) || null : null);
      }

      const calleePart = call.participants.find((p) => p.userId !== call.initiatorId);
      const wasConnected = calleePart?.state === 'CONNECTED' || (calleePart?.joinedAt != null && calleePart?.leftAt != null);

      let status = 'completed';
      if (call.state === 'REJECTED') {
        status = 'rejected';
      } else if (call.state === 'INITIATED' || call.state === 'RINGING' || (!wasConnected && call.state === 'ENDED')) {
        status = isInitiator ? 'cancelled' : 'missed';
      }

      let durationSeconds = 0;
      if (wasConnected && call.startedAt && call.endedAt) {
        durationSeconds = Math.max(0, Math.floor((call.endedAt.getTime() - call.startedAt.getTime()) / 1000));
      }

      return {
        id: call.id,
        initiatorId: call.initiatorId,
        isOutgoing: isInitiator,
        state: call.state,
        status,
        startedAt: call.startedAt,
        endedAt: call.endedAt,
        durationSeconds,
        isVideo,
        isGroup: !!isGroup,
        groupName: groupName || undefined,
        conversationId: conversationId || undefined,
        contactId: isGroup ? conversationId : (contactUser?.id || (isInitiator ? otherParticipant?.userId : call.initiatorId)),
        contactName: isGroup ? (groupName || 'Panggilan Grup') : (contactUser?.username || 'Kontak'),
        contactPhone: contactUser?.phoneNumber || null
      };
    });
  }

  async clearCallHistory(userId: string) {
    // Delete all call participant records for this user
    await this.prisma.callParticipant.deleteMany({
      where: { userId }
    });

    // Delete any orphaned calls that have no participants left
    await this.prisma.call.deleteMany({
      where: {
        participants: {
          none: {}
        }
      }
    });

    return { success: true, message: 'Riwayat panggilan berhasil dibersihkan' };
  }

  async deleteCallFromHistory(userId: string, callId: string) {
    // Delete this user's participation in this call
    await this.prisma.callParticipant.deleteMany({
      where: {
        callId,
        userId
      }
    });

    // Delete the call if no participants remain
    await this.prisma.call.deleteMany({
      where: {
        id: callId,
        participants: {
          none: {}
        }
      }
    });

    return { success: true, message: 'Log panggilan berhasil dihapus' };
  }
}
