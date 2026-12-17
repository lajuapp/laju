import {
  Injectable,
  NotFoundException,
  ForbiddenException,
  BadRequestException,
  Optional
} from '@nestjs/common';
import * as crypto from 'crypto';
import * as bcrypt from 'bcryptjs';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';

import { RedisService } from '../../infrastructure/redis/redis.service';
import { SeaweedFsService } from '../../infrastructure/seaweedfs/seaweedfs.service';
import { withPersonalConvLock } from '../../common/utils/pair-lock';
import { CreateConversationDto, AddMemberDto, ChangeMemberRoleDto, UpdateConversationDto, UpdateConversationPreferencesDto, LiveLocationUpdateDto } from './dto/conversation.dto';
import { ConversationType, ConversationRole } from '@secure-messenger/shared-types';

@Injectable()
export class ConversationsService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService,
    @Optional() private readonly seaweedFs?: SeaweedFsService
  ) {}

  /**
   * Resolve identifier (UUID, username with/without @, email, or phone number) to a User record
   */
  private async resolveUser(identifier: string, tx?: any): Promise<any> {
    if (!identifier || typeof identifier !== 'string') return null;
    const cleanId = identifier.trim();
    if (!cleanId || cleanId.startsWith('conv-') || cleanId.startsWith('grp-') || cleanId === 'm-you') {
      return null;
    }

    const prismaClient = tx || this.prisma;
    const cleanUsername = cleanId.startsWith('@') ? cleanId.substring(1) : cleanId;
    const digitsOnly = cleanId.replace(/\D/g, '');

    // 1. Direct match by ID (UUID only)
    const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(cleanId);
    if (isUuid) {
      try {
        const byId = await prismaClient.user.findUnique({
          where: { id: cleanId }
        });
        if (byId) return byId;
      } catch (_) {}
    }

    // 2. Match by username (case-insensitive)
    const byUsername = await prismaClient.user.findFirst({
      where: {
        OR: [
          { username: { equals: cleanId, mode: 'insensitive' } },
          { username: { equals: cleanUsername, mode: 'insensitive' } }
        ]
      }
    });
    if (byUsername) return byUsername;

    // 3. Match by email (case-insensitive)
    if (cleanId.includes('@')) {
      const byEmail = await prismaClient.user.findFirst({
        where: { email: { equals: cleanId, mode: 'insensitive' } }
      });
      if (byEmail) return byEmail;
    }

    // 4. Match by phoneNumber
    if (digitsOnly.length >= 6) {
      const byPhone = await prismaClient.user.findFirst({
        where: {
          OR: [
            { phoneNumber: cleanId },
            { phoneNumber: `+${digitsOnly}` },
            { phoneNumber: digitsOnly },
            { phoneNumber: { contains: digitsOnly } }
          ]
        }
      });
      if (byPhone) return byPhone;
    }

    return null;
  }

  async createConversation(currentUserId: string, dto: CreateConversationDto) {
    if (!dto.participantUserIds || !Array.isArray(dto.participantUserIds) || dto.participantUserIds.length === 0) {
      throw new BadRequestException('Daftar peserta tidak boleh kosong');
    }

    // Ensure current authenticated user exists
    const currentUser = await this.prisma.user.findUnique({
      where: { id: currentUserId }
    });
    if (!currentUser) {
      throw new NotFoundException('Pengguna saat ini tidak ditemukan');
    }

    // Resolve all participant identifiers in parallel
    const resolvedParticipants = await Promise.all(
      dto.participantUserIds.map(async (rawId) => ({
        raw: rawId,
        user: await this.resolveUser(rawId),
      }))
    );

    if (dto.type === ConversationType.PERSONAL) {
      const target = resolvedParticipants[0];
      if (!target || !target.user) {
        throw new NotFoundException(
          `Kontak tujuan "${target?.raw || 'tidak diketahui'}" tidak ditemukan di sistem LAJU`
        );
      }

      if (target.user.id === currentUserId) {
        throw new BadRequestException('Tidak dapat membuat percakapan dengan akun sendiri');
      }

      const otherUserId = target.user.id;
      const allUserIds = [currentUserId, otherUserId];

      // Serialize PERSONAL check-then-create per canonical user pair to prevent duplicate 1-on-1 rooms
      return withPersonalConvLock(this.redis, currentUserId, otherUserId, async () => {
        const existing = await this.prisma.conversation.findFirst({
          where: {
            type: 'PERSONAL',
            AND: [
              { members: { some: { userId: currentUserId, leftAt: null } } },
              { members: { some: { userId: otherUserId, leftAt: null } } }
            ]
          },
          include: {
            members: {
              include: {
                user: {
                  select: { id: true, username: true, phoneNumber: true, status: true, trustScore: true, e2eePublicKey: true }
                }
              }
            }
          }
        });

        if (existing) {
          return existing;
        }

        return this.prisma.$transaction(async (tx) => {
          const conv = await tx.conversation.create({
            data: {
              type: dto.type,
              title: dto.title || null
            }
          });

          // Add members with valid resolved user IDs
          for (const userId of allUserIds) {
            await tx.conversationMember.create({
              data: {
                conversationId: conv.id,
                userId,
                role: ConversationRole.MEMBER
              }
            });
          }

          // Create conversation event
          await tx.conversationEvent.create({
            data: {
              conversationId: conv.id,
              eventType: 'CONVERSATION_CREATED',
              payload: JSON.stringify({
                type: dto.type,
                creatorId: currentUserId,
                participants: allUserIds
              })
            }
          });

          return tx.conversation.findUnique({
            where: { id: conv.id },
            include: {
              members: {
                include: {
                  user: {
                    select: { id: true, username: true, phoneNumber: true, status: true, trustScore: true, e2eePublicKey: true }
                  }
                }
              }
            }
          });
        });
      });
    } else {
      // GROUP conversation
      const validMemberIds = resolvedParticipants
        .filter((p) => p.user && p.user.id !== currentUserId)
        .map((p) => p.user.id);

      const uniqueMemberIds = Array.from(new Set(validMemberIds));
      if (uniqueMemberIds.length === 0) {
        throw new BadRequestException('Minimal harus memilih 1 anggota kontak yang valid di sistem LAJU');
      }

      return this.prisma.$transaction(async (tx) => {
        const conv = await (tx.conversation as any).create({
          data: {
            type: dto.type,
            title: dto.title || 'Grup Baru',
            description: dto.description || null,
            avatarUrl: dto.avatarUrl || null,
            ...(dto.disappearingSeconds && dto.disappearingSeconds > 0
              ? { disappearingSeconds: dto.disappearingSeconds }
              : {}),
            ...(dto.permissions ? { permissions: dto.permissions } : {})
          }
        });

        // Bulk-insert creator (OWNER) + all group members in 1 query when createMany is available
        if (typeof tx.conversationMember.createMany === 'function') {
          await tx.conversationMember.createMany({
            data: [
              { conversationId: conv.id, userId: currentUserId, role: ConversationRole.OWNER },
              ...uniqueMemberIds.map((memberId) => ({
                conversationId: conv.id,
                userId: memberId,
                role: ConversationRole.MEMBER,
              })),
            ],
            skipDuplicates: true,
          });
        } else {
          await tx.conversationMember.create({
            data: {
              conversationId: conv.id,
              userId: currentUserId,
              role: ConversationRole.OWNER
            }
          });
          for (const memberId of uniqueMemberIds) {
            await tx.conversationMember.create({
              data: {
                conversationId: conv.id,
                userId: memberId,
                role: ConversationRole.MEMBER
              }
            });
          }
        }

        // Create conversation event
        await tx.conversationEvent.create({
          data: {
            conversationId: conv.id,
            eventType: 'CONVERSATION_CREATED',
            payload: JSON.stringify({
              type: dto.type,
              creatorId: currentUserId,
              title: dto.title || 'Grup Baru',
              description: dto.description || null,
              participants: [currentUserId, ...uniqueMemberIds]
            })
          }
        });

        if (dto.description && this.redis) {
          try {
            await this.redis.set(`conversation:${conv.id}:description`, dto.description);
          } catch (_) {}
        }
        if (dto.avatarUrl && this.redis) {
          try {
            await this.redis.set(`conversation:${conv.id}:avatarUrl`, dto.avatarUrl);
          } catch (_) {}
        }
        if (dto.permissions && this.redis) {
          try {
            await this.redis.set(`conversation:${conv.id}:permissions`, JSON.stringify(dto.permissions));
          } catch (_) {}
        }
        if (dto.wallpaperId && this.redis) {
          try {
            await this.redis.set(`conversation:${conv.id}:wallpaperId`, dto.wallpaperId);
          } catch (_) {}
        }
        if (dto.killPin && this.redis) {
          try {
            const hash = crypto.createHash('sha256').update(dto.killPin.trim()).digest('hex');
            await this.redis.set(`conversation:${conv.id}:killPinHash`, hash);
            const authList = [currentUserId, ...(dto.authorizedWipeUserIds || [])];
            await this.redis.set(
              `conversation:${conv.id}:authorizedWipeUserIds`,
              JSON.stringify(Array.from(new Set(authList)))
            );
          } catch (_) {}
        }

        // Notify other members via Redis event stream
        try {
          const publisher = this.redis?.getClient();
          if (publisher) {
            const payload = JSON.stringify({
              type: 'NEW_CONVERSATION',
              conversationId: conv.id,
              title: dto.title || 'Grup Baru',
              creatorId: currentUserId
            });
            for (const memberId of uniqueMemberIds) {
              publisher.publish(`user:${memberId}`, payload).catch(() => {});
            }
          }
        } catch (_) {}

        const created = await tx.conversation.findUnique({
          where: { id: conv.id },
          include: {
            members: {
              include: {
                user: {
                  select: { id: true, username: true, phoneNumber: true, status: true, trustScore: true, e2eePublicKey: true }
                }
              }
            }
          }
        });

        return {
          ...created,
          description: dto.description || null,
          avatarUrl: dto.avatarUrl || null,
          wallpaperId: dto.wallpaperId || null,
          hasKillPin: !!dto.killPin,
          authorizedWipeUserIds: dto.killPin ? [currentUserId, ...(dto.authorizedWipeUserIds || [])] : []
        };
      });
    }
  }

  private async redisMgetSafe(keys: string[]): Promise<(string | null)[]> {
    if (keys.length === 0 || !this.redis) return keys.map(() => null);
    try {
      if (typeof this.redis.mget === 'function') {
        return await this.redis.mget(keys);
      }
      return await Promise.all(keys.map((k) => this.redis.get(k).catch(() => null)));
    } catch (_) {
      return keys.map(() => null);
    }
  }

  async listUserConversations(userId: string) {
    const convs = await this.prisma.conversation.findMany({
      where: {
        members: { some: { userId, leftAt: null } }
      },
      orderBy: { updatedAt: 'desc' },
      include: {
        members: {
          where: { leftAt: null },
          include: {
            user: {
              select: { id: true, username: true, phoneNumber: true, status: true, trustScore: true, avatarUrl: true, e2eePublicKey: true }
            }
          }
        },
        messages: {
          orderBy: { sequence: 'desc' },
          take: 1
        }
      }
    });

    if (convs.length === 0) {
      return [];
    }

    // Collect all unique user & conversation Redis keys and fetch in a single batched MGET
    const uniqueUserIds = new Set<string>();
    const groupConvIds: string[] = [];
    const allConvIds: string[] = [];

    for (const conv of convs) {
      allConvIds.push(conv.id);
      if (conv.type === 'GROUP') {
        groupConvIds.push(conv.id);
      }
      for (const m of conv.members) {
        uniqueUserIds.add(m.userId);
      }
    }

    const userIdList = Array.from(uniqueUserIds);
    const allKeys: string[] = [];
    const keyIndex = new Map<string, number>();
    const registerKey = (key: string) => {
      if (!keyIndex.has(key)) {
        keyIndex.set(key, allKeys.length);
        allKeys.push(key);
      }
    };

    for (const uid of userIdList) {
      registerKey(`user:${uid}:avatar`);
      registerKey(`user:${uid}:about`);
      registerKey(`user:${uid}:online`);
    }
    for (const cid of groupConvIds) {
      registerKey(`conversation:${cid}:avatarUrl`);
    }
    for (const cid of allConvIds) {
      registerKey(`conversation:${cid}:purgedAt`);
    }

    const values = await this.redisMgetSafe(allKeys);
    const getVal = (key: string): string | null => {
      const idx = keyIndex.get(key);
      return idx !== undefined ? (values[idx] ?? null) : null;
    };

    return convs.map((conv) => {
      const enrichedMembers = conv.members.map((m) => {
        const avatarUrl = getVal(`user:${m.userId}:avatar`) || (m.user as any).avatarUrl || null;
        const about = getVal(`user:${m.userId}:about`);
        const onlineRaw = getVal(`user:${m.userId}:online`);
        return {
          ...m,
          user: {
            ...m.user,
            avatarUrl,
            about: about ?? 'Available',
            isOnline: onlineRaw === '1'
          }
        };
      });

      const convAvatarUrl = conv.type === 'GROUP' ? getVal(`conversation:${conv.id}:avatarUrl`) : null;
      const purgedAt = getVal(`conversation:${conv.id}:purgedAt`);

      const myMembership: any = conv.members.find((m) => m.userId === userId);
      const otherMember = conv.type === 'PERSONAL'
        ? enrichedMembers.find((m) => m.userId !== userId)
        : null;
      const convIsOnline = otherMember ? (otherMember.user as any).isOnline === true : false;

      return {
        ...conv,
        isOnline: convIsOnline,
        avatarUrl: conv.avatarUrl ?? convAvatarUrl ?? undefined,
        purgedAt: purgedAt ?? undefined,
        disappearingSeconds: (conv as any).disappearingSeconds ?? null,
        permissions: (conv as any).permissions ?? undefined,
        inviteCode: (conv as any).inviteCode ?? undefined,
        isPinned: !!myMembership?.isPinned,
        isArchived: !!myMembership?.isArchived,
        isLocked: !!myMembership?.isLocked,
        isMuted: !!myMembership?.isMuted,
        isFavorite: !!myMembership?.isFavorite,
        labels: Array.isArray(myMembership?.labels) ? myMembership.labels : [],
        members: enrichedMembers
      };
    });
  }

  async getConversation(userId: string, conversationId: string) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const conv = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      include: {
        members: {
          where: { leftAt: null },
          include: {
            user: { select: { id: true, username: true, phoneNumber: true, status: true, trustScore: true, e2eePublicKey: true } }
          }
        }
      }
    });

    if (!conv) {
      return null;
    }

    // Single batched Redis MGET for all member profiles + conversation metadata
    const allKeys: string[] = [];
    const keyIndex = new Map<string, number>();
    const registerKey = (key: string) => {
      if (!keyIndex.has(key)) {
        keyIndex.set(key, allKeys.length);
        allKeys.push(key);
      }
    };

    for (const m of conv.members) {
      registerKey(`user:${m.userId}:avatar`);
      registerKey(`user:${m.userId}:about`);
      registerKey(`user:${m.userId}:online`);
    }
    const metaKeys = [
      `conversation:${conversationId}:description`,
      `conversation:${conversationId}:avatarUrl`,
      `conversation:${conversationId}:permissions`,
      `conversation:${conversationId}:wallpaperId`,
      `conversation:${conversationId}:killPinHash`,
      `conversation:${conversationId}:authorizedWipeUserIds`,
      `conversation:${conversationId}:purgedAt`,
    ];
    for (const k of metaKeys) registerKey(k);

    const vals = await this.redisMgetSafe(allKeys);
    const getVal = (key: string): string | null => {
      const idx = keyIndex.get(key);
      return idx !== undefined ? (vals[idx] ?? null) : null;
    };

    const enrichedMembers = conv.members.map((m) => ({
      ...m,
      user: {
        ...m.user,
        avatarUrl: getVal(`user:${m.userId}:avatar`) || (m.user as any).avatarUrl || null,
        about: getVal(`user:${m.userId}:about`) ?? 'Available',
        isOnline: getVal(`user:${m.userId}:online`) === '1',
      }
    }));

    const otherMember = conv.type === 'PERSONAL'
      ? enrichedMembers.find((m) => m.userId !== userId)
      : null;
    const convIsOnline = otherMember ? (otherMember.user as any).isOnline === true : false;

    const description = getVal(metaKeys[0]);
    const avatarUrl = getVal(metaKeys[1]);
    const permissionsStr = getVal(metaKeys[2]);
    const wallpaperId = getVal(metaKeys[3]);
    const killPinHash = getVal(metaKeys[4]);
    const authWipeStr = getVal(metaKeys[5]);
    const purgedAt = getVal(metaKeys[6]);

    let permissions: any = (conv as any).permissions ?? undefined;
    if (!permissions && permissionsStr) {
      try {
        permissions = JSON.parse(permissionsStr);
      } catch (_) {}
    }

    let authorizedWipeUserIds: string[] = [];
    if (authWipeStr) {
      try {
        authorizedWipeUserIds = JSON.parse(authWipeStr);
      } catch (_) {}
    }

    return {
      ...conv,
      isOnline: convIsOnline,
      description: conv.description ?? description ?? undefined,
      avatarUrl: conv.avatarUrl ?? avatarUrl ?? undefined,
      wallpaperId: wallpaperId ?? undefined,
      hasKillPin: !!killPinHash,
      authorizedWipeUserIds,
      purgedAt: purgedAt ?? undefined,
      disappearingSeconds: (conv as any).disappearingSeconds ?? null,
      inviteCode: (conv as any).inviteCode ?? undefined,
      permissions,
      isPinned: !!(member as any).isPinned,
      isArchived: !!(member as any).isArchived,
      isLocked: !!(member as any).isLocked,
      isMuted: !!(member as any).isMuted,
      isFavorite: !!(member as any).isFavorite,
      labels: Array.isArray((member as any).labels) ? (member as any).labels : [],
      members: enrichedMembers
    };
  }

  async addMember(userId: string, conversationId: string, dto: AddMemberDto) {
    const conv: any = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      select: { id: true, type: true, permissions: true }
    });
    if (!conv) {
      throw new NotFoundException('Conversation not found');
    }
    if (conv.type !== 'GROUP') {
      throw new BadRequestException('Cannot add members to a direct personal chat');
    }

    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    const perms = (conv.permissions && typeof conv.permissions === 'object') ? conv.permissions : {};
    const canNonAdminAdd = perms.canAddMembers === true;
    const isAdminOrOwner = member?.role === 'OWNER' || member?.role === 'ADMIN';
    if (!member || (!isAdminOrOwner && !canNonAdminAdd)) {
      throw new ForbiddenException('Only owner or admin can add members');
    }

    const assignedRole = dto.role || 'MEMBER';
    if (assignedRole === 'OWNER') {
      throw new ForbiddenException('Cannot assign OWNER role when adding a member; use transfer-ownership instead');
    }
    if (assignedRole === 'ADMIN' && member.role !== 'OWNER') {
      throw new ForbiddenException('Only group owner can add members with ADMIN role');
    }

    const targetUser = await this.resolveUser(dto.userId);
    if (!targetUser) {
      throw new NotFoundException(`Pengguna "${dto.userId}" tidak ditemukan di sistem LAJU`);
    }
    const resolvedUserId = targetUser.id;

    return this.prisma.$transaction(async (tx) => {
      const existing = await tx.conversationMember.findUnique({
        where: {
          conversationId_userId: { conversationId, userId: resolvedUserId }
        }
      });

      if (existing && !existing.leftAt) {
        throw new BadRequestException('User is already a member');
      }

      if (existing && existing.leftAt) {
        await tx.conversationMember.update({
          where: { id: existing.id },
          data: { leftAt: null, role: assignedRole, joinedAt: new Date() }
        });
      } else {
        await tx.conversationMember.create({
          data: {
            conversationId,
            userId: resolvedUserId,
            role: assignedRole
          }
        });
      }

      await tx.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'MEMBER_ADDED',
          payload: JSON.stringify({ userId: resolvedUserId, addedBy: userId })
        }
      });

      this.invalidateConversationMembersCache(conversationId);
      return { success: true };
    });
  }

  async leaveGroup(userId: string, conversationId: string, newOwnerUserId?: string) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new NotFoundException('Not a member');
    }

    await this.prisma.$transaction(async (tx) => {
      if (member.role === 'OWNER') {
        const otherActiveMembers = await tx.conversationMember.findMany({
          where: { conversationId, userId: { not: userId }, leftAt: null },
          orderBy: [
            { role: 'asc' }, // ADMIN comes before MEMBER alphabetically
            { joinedAt: 'asc' }
          ]
        });

        if (otherActiveMembers.length > 0) {
          const targetNewOwner = newOwnerUserId
            ? otherActiveMembers.find((m) => m.userId === newOwnerUserId) || otherActiveMembers[0]
            : otherActiveMembers[0];

          await tx.conversationMember.update({
            where: { id: targetNewOwner.id },
            data: { role: 'OWNER' }
          });

          await tx.conversationEvent.create({
            data: {
              conversationId,
              eventType: 'OWNERSHIP_TRANSFERRED',
              payload: JSON.stringify({ previousOwnerId: userId, newOwnerId: targetNewOwner.userId })
            }
          });
        }
      }

      await tx.conversationMember.update({
        where: { id: member.id },
        data: { leftAt: new Date() }
      });

      await tx.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'MEMBER_LEFT',
          payload: JSON.stringify({ userId })
        }
      });
    });

    this.invalidateConversationMembersCache(conversationId);

    try {
      const activeMembers = await this.prisma.conversationMember.findMany({
        where: { conversationId, leftAt: null },
        select: { userId: true }
      });
      const publisher = this.redis.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'MEMBER_LEFT',
          conversationId,
          userId
        });
        for (const m of activeMembers) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return { success: true };
  }

  async transferOwnership(userId: string, conversationId: string, newOwnerUserId: string) {
    const caller = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!caller || caller.role !== 'OWNER') {
      throw new ForbiddenException('Only the current group owner can transfer ownership');
    }

    if (userId === newOwnerUserId) {
      throw new BadRequestException('Cannot transfer ownership to yourself');
    }

    const target = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId: newOwnerUserId, leftAt: null }
    });
    if (!target) {
      throw new NotFoundException('Target user is not an active member of this group');
    }

    await this.prisma.$transaction([
      this.prisma.conversationMember.update({
        where: { id: caller.id },
        data: { role: 'ADMIN' }
      }),
      this.prisma.conversationMember.update({
        where: { id: target.id },
        data: { role: 'OWNER' }
      }),
      this.prisma.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'OWNERSHIP_TRANSFERRED',
          payload: JSON.stringify({ previousOwnerId: userId, newOwnerId: newOwnerUserId })
        }
      })
    ]);

    try {
      const activeMembers = await this.prisma.conversationMember.findMany({
        where: { conversationId, leftAt: null },
        select: { userId: true }
      });
      const publisher = this.redis.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'OWNERSHIP_TRANSFERRED',
          conversationId,
          previousOwnerId: userId,
          newOwnerId: newOwnerUserId
        });
        for (const m of activeMembers) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return { success: true, newOwnerId: newOwnerUserId };
  }

  async updateConversation(userId: string, conversationId: string, dto: UpdateConversationDto) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }
    const convRecord: any =
      typeof this.prisma.conversation?.findUnique === 'function'
        ? await this.prisma.conversation.findUnique({ where: { id: conversationId } })
        : null;
    const isAdminOrOwner = member.role === 'OWNER' || member.role === 'ADMIN';
    const perms = (convRecord?.permissions && typeof convRecord.permissions === 'object') ? convRecord.permissions : {};
    const isEditingPermissionsOrSecurity =
      dto.permissions !== undefined || dto.killPin !== undefined || dto.authorizedWipeUserIds !== undefined;
    const isPersonalDisappearingUpdate =
      convRecord?.type === 'PERSONAL' && dto.disappearingSeconds !== undefined && !isEditingPermissionsOrSecurity;
    if (!isPersonalDisappearingUpdate) {
      if (isEditingPermissionsOrSecurity && !isAdminOrOwner) {
        throw new ForbiddenException('Only owner or admin can update group permissions');
      }
      if (!isAdminOrOwner && perms.canEditGroupInfo !== true) {
        throw new ForbiddenException('Only owner or admin can update group info');
      }
    }

    if (
      (dto.killPin !== undefined || dto.authorizedWipeUserIds !== undefined) &&
      member.role !== 'OWNER'
    ) {
      throw new ForbiddenException('Hanya pemilik grup (Owner) yang dapat mengubah sandi darurat atau izin penghancuran grup');
    }

    const updateData: any = {};
    if (dto.title !== undefined) {
      updateData.title = dto.title;
    }
    if (dto.description !== undefined) {
      updateData.description = dto.description;
    }
    if (dto.avatarUrl !== undefined) {
      updateData.avatarUrl = dto.avatarUrl;
    }
    if (dto.disappearingSeconds !== undefined) {
      updateData.disappearingSeconds = dto.disappearingSeconds && dto.disappearingSeconds > 0 ? dto.disappearingSeconds : null;
    }
    if (dto.permissions !== undefined) {
      updateData.permissions = dto.permissions;
    }

    const updated = await this.prisma.$transaction(async (tx) => {
      const conv = await tx.conversation.update({
        where: { id: conversationId },
        data: updateData,
        include: {
          members: {
            where: { leftAt: null },
            include: { user: { select: { id: true, username: true, status: true } } }
          }
        }
      });

      await tx.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'CONVERSATION_UPDATED',
          payload: JSON.stringify({
            updatedBy: userId,
            title: dto.title,
            description: dto.description,
            permissions: dto.permissions
          })
        }
      });

      if (dto.description !== undefined && this.redis) {
        try {
          await this.redis.set(`conversation:${conversationId}:description`, dto.description);
        } catch (_) {}
      }
      if (dto.permissions !== undefined && this.redis) {
        try {
          await this.redis.set(`conversation:${conversationId}:permissions`, JSON.stringify(dto.permissions));
        } catch (_) {}
      }
      if (dto.avatarUrl !== undefined && this.redis) {
        try {
          if (dto.avatarUrl) {
            await this.redis.set(`conversation:${conversationId}:avatarUrl`, dto.avatarUrl);
          } else {
            await this.redis.del(`conversation:${conversationId}:avatarUrl`);
          }
        } catch (_) {}
      }
      if (dto.wallpaperId !== undefined && this.redis) {
        try {
          if (dto.wallpaperId) {
            await this.redis.set(`conversation:${conversationId}:wallpaperId`, dto.wallpaperId);
          } else {
            await this.redis.del(`conversation:${conversationId}:wallpaperId`);
          }
        } catch (_) {}
      }
      if (dto.killPin !== undefined && this.redis) {
        try {
          if (dto.killPin) {
            const hash = crypto.createHash('sha256').update(dto.killPin.trim()).digest('hex');
            await this.redis.set(`conversation:${conversationId}:killPinHash`, hash);
          } else {
            await this.redis.del(`conversation:${conversationId}:killPinHash`);
            await this.redis.del(`conversation:${conversationId}:authorizedWipeUserIds`);
          }
        } catch (_) {}
      }
      if (dto.authorizedWipeUserIds !== undefined && this.redis) {
        try {
          await this.redis.set(
            `conversation:${conversationId}:authorizedWipeUserIds`,
            JSON.stringify(dto.authorizedWipeUserIds)
          );
        } catch (_) {}
      }

      try {
        const publisher = this.redis?.getClient();
        if (publisher) {
          const payload = JSON.stringify({
            type: 'CONVERSATION_UPDATED',
            conversationId,
            title: conv.title,
            avatarUrl: dto.avatarUrl,
            description: dto.description,
            updatedBy: userId
          });
          for (const m of conv.members) {
            publisher.publish(`user:${m.userId}`, payload).catch(() => {});
          }
        }
      } catch (_) {}

      return {
        ...conv,
        description: dto.description,
        avatarUrl: dto.avatarUrl,
        permissions: dto.permissions,
        wallpaperId: dto.wallpaperId
      };
    });

    return updated;
  }

  async changeMemberRole(userId: string, conversationId: string, targetUserId: string, role: ConversationRole) {
    const caller = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!caller || (caller.role !== 'OWNER' && caller.role !== 'ADMIN')) {
      throw new ForbiddenException('Only owner or admin can manage member roles');
    }

    if (role === 'OWNER') {
      throw new ForbiddenException('Cannot promote directly to OWNER; use transfer-ownership instead');
    }

    const target = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId: targetUserId, leftAt: null }
    });
    if (!target) {
      throw new NotFoundException('Member not found in this conversation');
    }

    if (target.role === 'OWNER') {
      throw new ForbiddenException('Cannot modify role of the group owner');
    }

    if (caller.role !== 'OWNER' && (target.role === 'ADMIN' || role === 'ADMIN')) {
      throw new ForbiddenException('Only group owner can promote or demote admins');
    }

    await this.prisma.$transaction([
      this.prisma.conversationMember.update({
        where: { id: target.id },
        data: { role }
      }),
      this.prisma.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'MEMBER_ROLE_CHANGED',
          payload: JSON.stringify({ targetUserId, role, changedBy: userId })
        }
      })
    ]);

    return { success: true, targetUserId, role };
  }

  async removeMember(userId: string, conversationId: string, targetUserId: string) {
    const caller = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!caller || (caller.role !== 'OWNER' && caller.role !== 'ADMIN')) {
      throw new ForbiddenException('Only owner or admin can remove members');
    }

    const target = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId: targetUserId, leftAt: null }
    });
    if (!target) {
      throw new NotFoundException('Member not found in this conversation');
    }

    if (target.role === 'OWNER') {
      throw new ForbiddenException('Cannot remove group owner');
    }
    if (target.role === 'ADMIN' && caller.role !== 'OWNER') {
      throw new ForbiddenException('Only group owner can remove an admin');
    }

    await this.prisma.$transaction([
      this.prisma.conversationMember.update({
        where: { id: target.id },
        data: { leftAt: new Date() }
      }),
      this.prisma.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'MEMBER_REMOVED',
          payload: JSON.stringify({ targetUserId, removedBy: userId })
        }
      })
    ]);

    this.invalidateConversationMembersCache(conversationId);
    return { success: true };
  }

  async listMessages(userId: string, conversationId: string, limitStr?: string, cursorStr?: string) {
    let effectiveConversationId = conversationId;
    let member = await this.prisma.conversationMember.findFirst({
      where: { conversationId: effectiveConversationId, userId, leftAt: null }
    });

    if (!member && conversationId.startsWith('conv-')) {
      const targetIdentifier = conversationId.substring(5).trim();
      const targetUser = await this.resolveUser(targetIdentifier);
      if (targetUser && targetUser.id !== userId) {
        const otherUserId = targetUser.id;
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
          effectiveConversationId = existingConv.id;
          member = await this.prisma.conversationMember.findFirst({
            where: { conversationId: effectiveConversationId, userId, leftAt: null }
          });
        }
      }
    }

    if (!member) {
      if (conversationId.startsWith('conv-')) {
        return {
          conversationId,
          messages: [],
          count: 0,
          isTyping: false,
          typingUsers: []
        };
      }
      throw new ForbiddenException('Not a member of this conversation');
    }

    const parsedLimit = limitStr ? parseInt(limitStr, 10) : 50;
    const limit = Number.isFinite(parsedLimit) && parsedLimit > 0 ? Math.min(parsedLimit, 100) : 50;
    const parsedCursor = cursorStr ? parseInt(cursorStr, 10) : undefined;
    const cursor = parsedCursor !== undefined && Number.isFinite(parsedCursor) && parsedCursor >= 0 ? parsedCursor : undefined;

    const nowDate = new Date();
    const deletedForMeRows = await (this.prisma as any).deletedMessageForUser.findMany({
      where: { userId },
      select: { messageId: true }
    }).catch(() => []);
    const deletedForMeIds: string[] = deletedForMeRows.map((r: any) => r.messageId);

    const whereClause: any = {
      conversationId: effectiveConversationId,
      AND: [
        {
          OR: [
            { deletedAt: null },
            { state: 'DELETED' }
          ]
        },
        {
          OR: [
            { expiresAt: null },
            { expiresAt: { gt: nowDate } }
          ]
        }
      ],
      ...(deletedForMeIds.length > 0 ? { id: { notIn: deletedForMeIds } } : {})
    };
    if (member?.clearedAt) {
      whereClause.createdAt = { gt: member.clearedAt };
    }
    if (cursor !== undefined) {
      whereClause.sequence = { gt: cursor };
    }

    const messages = await this.prisma.message.findMany({
      where: whereClause,
      take: limit,
      orderBy: { sequence: cursor !== undefined ? 'asc' : 'desc' },
      include: {
        senderUser: {
          select: { id: true, username: true }
        },
        reactions: {
          select: {
            id: true,
            userId: true,
            emoji: true,
            createdAt: true
          }
        },
        deliveries: {
          select: {
            deviceId: true,
            status: true,
            readAt: true,
            deliveredAt: true
          }
        }
      }
    });

    if (cursor === undefined) {
      messages.reverse();
    }

    // Check if other members are currently typing in this conversation
    let isTyping = false;
    const typingUsers: string[] = [];
    const convTyping = this.typingMap.get(effectiveConversationId);
    if (convTyping) {
      const now = Date.now();
      for (const [tUserId, tInfo] of Array.from(convTyping.entries())) {
        if (now - tInfo.timestamp > 3500) {
          convTyping.delete(tUserId);
        } else if (tUserId !== userId) {
          isTyping = true;
          if (tInfo.username) {
            typingUsers.push(tInfo.username);
          }
        }
      }
      if (convTyping.size === 0) {
        this.typingMap.delete(effectiveConversationId);
      }
    }

    const [convInfo, metaVals] = await Promise.all([
      this.prisma.conversation.findUnique({
        where: { id: effectiveConversationId },
        include: {
          members: {
            where: { leftAt: null },
            select: {
              userId: true,
              role: true,
              user: { select: { e2eePublicKey: true } }
            }
          }
        }
      }),
      this.redisMgetSafe([
        `conversation:${effectiveConversationId}:purgedAt`,
        `conversation:${effectiveConversationId}:avatarUrl`,
        `conversation:${effectiveConversationId}:description`,
      ]),
    ]);

    const purgedAt = metaVals[0];
    const convAvatarUrl = metaVals[1];
    const convDesc = metaVals[2];

    let peerOnline = false;
    let otherUserId: string | undefined;
    if (convInfo?.type === 'PERSONAL') {
      const other = convInfo.members.find((m) => m.userId !== userId);
      if (other) {
        otherUserId = other.userId;
        const onlineRaw = await this.redis?.get(`user:${other.userId}:online`).catch(() => null);
        peerOnline = onlineRaw === '1';
      }
    }

    let groupInfo: any = undefined;
    if (convInfo?.type === 'GROUP') {
      const isMember = convInfo.members.some((m) => m.userId === userId);
      const currentRole = convInfo.members.find((m) => m.userId === userId)?.role;
      groupInfo = {
        title: convInfo.title,
        description: convDesc ?? convInfo.description ?? undefined,
        avatarUrl: convAvatarUrl ?? convInfo.avatarUrl ?? undefined,
        memberCount: convInfo.members.length,
        isMember,
        role: currentRole
      };
    }

    const memberPublicKeys: Record<string, string> = {};
    if (convInfo?.members) {
      for (const m of convInfo.members as any[]) {
        const pk = m?.user?.e2eePublicKey;
        if (typeof pk === 'string' && pk.length > 0) {
          memberPublicKeys[m.userId] = pk;
        }
      }
    }

    return {
      conversationId,
      messages,
      count: messages.length,
      isTyping,
      typingUsers,
      peerOnline,
      otherUserId,
      memberPublicKeys,
      groupInfo,
      purgedAt: purgedAt ?? undefined
    };
  }

  private readonly typingMap = new Map<string, Map<string, { timestamp: number; username?: string }>>();

  private invalidateConversationMembersCache(conversationId: string) {
    if (typeof this.redis?.del === 'function') {
      this.redis.del(`conv:members:${conversationId}`).catch(() => {});
    }
  }

  private async getCachedActiveMembers(
    conversationId: string
  ): Promise<Array<{ userId: string; username?: string }>> {
    const cacheKey = `conv:members:${conversationId}`;
    if (this.redis) {
      try {
        const cached = await this.redis.get(cacheKey);
        if (cached) {
          const parsed = JSON.parse(cached);
          if (Array.isArray(parsed)) return parsed;
        }
      } catch (_) {}
    }

    const members = await this.prisma.conversationMember.findMany({
      where: { conversationId, leftAt: null },
      select: {
        userId: true,
        user: { select: { username: true } },
      },
    });
    const normalized = members.map((m) => ({
      userId: m.userId,
      username: m.user?.username,
    }));

    if (this.redis) {
      this.redis.set(cacheKey, JSON.stringify(normalized), 'EX', 60).catch(() => {});
    }
    return normalized;
  }

  async setTyping(userId: string, conversationId: string, isTyping: boolean) {
    const members = await this.getCachedActiveMembers(conversationId);
    const member = members.find((m) => m.userId === userId);
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    if (isTyping) {
      if (!this.typingMap.has(conversationId)) {
        // Bound map size to prevent unbounded memory growth
        if (this.typingMap.size >= 1000) {
          const oldestKey = this.typingMap.keys().next().value;
          if (oldestKey) this.typingMap.delete(oldestKey);
        }
        this.typingMap.set(conversationId, new Map());
      }
      this.typingMap.get(conversationId)!.set(userId, {
        timestamp: Date.now(),
        username: member.username,
      });
    } else {
      const convTyping = this.typingMap.get(conversationId);
      if (convTyping) {
        convTyping.delete(userId);
        if (convTyping.size === 0) {
          this.typingMap.delete(conversationId);
        }
      }
    }

    try {
      const publisher = this.redis.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'TYPING',
          conversationId,
          userId,
          username: member.username,
          isTyping
        });
        for (const m of members) {
          if (m.userId !== userId) {
            publisher.publish(`user:${m.userId}`, payload).catch(() => {});
          }
        }
      }
    } catch (_) {}

    return { success: true };
  }

  async deleteConversation(userId: string, conversationId: string) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const conv = await this.prisma.conversation.findUnique({
      where: { id: conversationId }
    });

    if (conv?.type === 'GROUP' && member.role !== 'OWNER') {
      throw new ForbiddenException('Only group owner can delete this group');
    }

    await this.deleteConversationAttachmentsBounded(conversationId);

    await this.prisma.conversation.delete({
      where: { id: conversationId }
    });

    this.invalidateConversationMembersCache(conversationId);
    return { success: true };
  }

  async destructiveWipe(userId: string, conversationId: string, pin: string) {
    if (!pin || typeof pin !== 'string') {
      throw new BadRequestException('PIN darurat wajib diisi');
    }

    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Bukan anggota dari obrolan grup ini');
    }

    const killPinHash = await this.redis?.get(`conversation:${conversationId}:killPinHash`).catch(() => null);
    if (!killPinHash) {
      throw new BadRequestException('Fitur sandi darurat belum diaktifkan pada grup ini');
    }

    // Verify authorized user: Owner is always authorized, or must be in authorizedWipeUserIds
    const authWipeStr = await this.redis?.get(`conversation:${conversationId}:authorizedWipeUserIds`).catch(() => null);
    let isAuthorized = member.role === 'OWNER';
    if (authWipeStr) {
      try {
        const list = JSON.parse(authWipeStr);
        if (Array.isArray(list) && list.includes(userId)) {
          isAuthorized = true;
        }
      } catch (_) {}
    }

    if (!isAuthorized) {
      throw new ForbiddenException('Anda tidak memiliki wewenang untuk menghancurkan riwayat grup ini');
    }

    // Verify PIN with stored hash (constant-time compare)
    const inputHash = crypto.createHash('sha256').update(pin.trim()).digest('hex');
    const aBuf = Buffer.from(inputHash, 'utf8');
    const bBuf = Buffer.from(killPinHash, 'utf8');
    if (aBuf.length !== bBuf.length || !crypto.timingSafeEqual(aBuf, bBuf)) {
      throw new ForbiddenException('PIN darurat salah');
    }

    // Clean up all attachments from SeaweedFS in bounded batches (avoids socket/RAM storm on large chats)
    await this.deleteConversationAttachmentsBounded(conversationId);

    // Permanently delete all messages in this conversation
    const deleteResult = await this.prisma.message.deleteMany({
      where: { conversationId }
    });

    // Create audit event
    try {
      await this.prisma.conversationEvent.create({
        data: {
          conversationId,
          eventType: 'CONVERSATION_PURGED',
          payload: JSON.stringify({
            purgedBy: userId,
            deletedCount: deleteResult.count,
            timestamp: new Date().toISOString()
          })
        }
      });
    } catch (_) {}

    const purgedAt = new Date().toISOString();

    // Clean up Redis caches and persist purged timestamp
    if (this.redis) {
      try {
        await this.redis.del(`conversation:${conversationId}:messages`);
        await this.redis.del(`conversation:${conversationId}:lastMessage`);
        await this.redis.set(`conversation:${conversationId}:purgedAt`, purgedAt);
      } catch (_) {}
    }

    // Broadcast realtime event to all conversation members
    try {
      const publisher = this.redis?.getClient();
      if (publisher) {
        const members = await this.prisma.conversationMember.findMany({
          where: { conversationId, leftAt: null },
          select: { userId: true }
        });
        const payload = JSON.stringify({
          type: 'CONVERSATION_PURGED',
          conversationId,
          purgedBy: userId,
          timestamp: purgedAt
        });
        for (const m of members) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

      return {
        success: true,
        deletedCount: deleteResult.count,
        message: 'Seluruh riwayat obrolan grup telah dihancurkan secara permanen'
      };
    }

  async deleteGroup(userId: string, conversationId: string, pin: string) {
    if (!pin || typeof pin !== 'string') {
      throw new BadRequestException('Sandi / PIN wajib diisi');
    }

    const conv = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      include: {
        members: true
      }
    });

    if (!conv) {
      throw new NotFoundException('Grup tidak ditemukan');
    }

    if (conv.type !== 'GROUP') {
      throw new BadRequestException('Hanya percakapan grup yang dapat dihapus');
    }

    // Check membership and OWNER role
    const currentMember = conv.members.find((m) => m.userId === userId && m.leftAt === null);
    if (!currentMember) {
      throw new ForbiddenException('Bukan anggota dari obrolan grup ini');
    }

    if (currentMember.role !== 'OWNER') {
      throw new ForbiddenException('Hanya Pemilik Grup (Owner) yang berhak menghapus grup');
    }

    // Verify PIN: Prioritize killPinHash if set; fallback to user's twoFactorPin
    const killPinHash = await this.redis?.get(`conversation:${conversationId}:killPinHash`).catch(() => null);
    if (killPinHash) {
      const inputHash = crypto.createHash('sha256').update(pin.trim()).digest('hex');
      const aBuf = Buffer.from(inputHash, 'utf8');
      const bBuf = Buffer.from(killPinHash, 'utf8');
      if (aBuf.length !== bBuf.length || !crypto.timingSafeEqual(aBuf, bBuf)) {
        throw new ForbiddenException('Sandi darurat grup salah');
      }
    } else {
      // Fallback: check user's twoFactorPin
      const user = await this.prisma.user.findUnique({
        where: { id: userId },
        select: { twoFactorPin: true }
      });
      if (user?.twoFactorPin) {
        const storedPin = user.twoFactorPin.trim();
        let valid = false;
        if (storedPin.startsWith('$2a$') || storedPin.startsWith('$2b$')) {
          valid = await bcrypt.compare(pin.trim(), storedPin);
        } else {
          valid = storedPin === pin.trim();
        }
        if (!valid) {
          throw new ForbiddenException('PIN akun salah');
        }
      } else {
        // If no PIN has been set anywhere, check for default or require length >= 4
        if (pin.trim().length < 4) {
          throw new BadRequestException('PIN minimal 4 digit');
        }
      }
    }

    // 1. Clean up attachments from SeaweedFS in bounded batches
    await this.deleteConversationAttachmentsBounded(conversationId);

    // 2. Broadcast realtime GROUP_DELETED event to all active members BEFORE deleting records
    const activeMembers = conv.members.filter((m) => m.leftAt === null);
    try {
      const publisher = this.redis?.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'GROUP_DELETED',
          conversationId,
          deletedBy: userId,
          timestamp: new Date().toISOString()
        });
        for (const m of activeMembers) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    // 3. Clean up Redis keys
    if (this.redis) {
      try {
        await Promise.all([
          this.redis.del(`conversation:${conversationId}:description`),
          this.redis.del(`conversation:${conversationId}:avatarUrl`),
          this.redis.del(`conversation:${conversationId}:wallpaperId`),
          this.redis.del(`conversation:${conversationId}:killPinHash`),
          this.redis.del(`conversation:${conversationId}:authorizedWipeUserIds`),
          this.redis.del(`conversation:${conversationId}:permissions`),
          this.redis.del(`conversation:${conversationId}:messages`),
          this.redis.del(`conversation:${conversationId}:lastMessage`),
          this.redis.del(`conversation:${conversationId}:purgedAt`)
        ]);
      } catch (_) {}
    }
    this.invalidateConversationMembersCache(conversationId);

    // 4. Cascade delete database records (messages, members, events, and conversation itself)
    await this.prisma.$transaction(async (tx) => {
      await tx.message.deleteMany({ where: { conversationId } });
      await tx.conversationMember.deleteMany({ where: { conversationId } });
      await tx.conversationEvent.deleteMany({ where: { conversationId } });
      await tx.conversationAccessGrant.deleteMany({ where: { conversationId } });
      await tx.conversation.delete({ where: { id: conversationId } });
    });

    return {
      success: true,
      message: 'Grup berhasil dihapus secara permanen untuk semua anggota'
    };
  }

  async clearChatForMe(userId: string, conversationId: string) {

    let effectiveConversationId = conversationId;
    let member = await this.prisma.conversationMember.findFirst({
      where: { conversationId: effectiveConversationId, userId, leftAt: null }
    });

    if (!member && conversationId.startsWith('conv-')) {
      const targetIdentifier = conversationId.substring(5).trim();
      const targetUser = await this.resolveUser(targetIdentifier);
      if (targetUser && targetUser.id !== userId) {
        const otherUserId = targetUser.id;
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
          effectiveConversationId = existingConv.id;
          member = await this.prisma.conversationMember.findFirst({
            where: { conversationId: effectiveConversationId, userId, leftAt: null }
          });
        }
      }
    }

    if (!member) {
      throw new ForbiddenException('Bukan anggota dari obrolan ini');
    }

    const now = new Date();
    await this.prisma.conversationMember.update({
      where: { id: member.id },
      data: { clearedAt: now }
    });

    return {
      success: true,
      conversationId: effectiveConversationId,
      clearedAt: now.toISOString()
    };
  }

  async clearChatForAll(userId: string, conversationId: string) {
    let effectiveConversationId = conversationId;
    let member = await this.prisma.conversationMember.findFirst({
      where: { conversationId: effectiveConversationId, userId, leftAt: null }
    });

    if (!member && conversationId.startsWith('conv-')) {
      const targetIdentifier = conversationId.substring(5).trim();
      const targetUser = await this.resolveUser(targetIdentifier);
      if (targetUser && targetUser.id !== userId) {
        const otherUserId = targetUser.id;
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
          effectiveConversationId = existingConv.id;
          member = await this.prisma.conversationMember.findFirst({
            where: { conversationId: effectiveConversationId, userId, leftAt: null }
          });
        }
      }
    }

    if (!member) {
      throw new ForbiddenException('Bukan anggota dari obrolan ini');
    }

    const conv = await this.prisma.conversation.findUnique({
      where: { id: effectiveConversationId }
    });
    if (!conv) {
      throw new NotFoundException('Obrolan tidak ditemukan');
    }

    if (conv.type === 'GROUP' && member.role !== 'OWNER' && member.role !== 'ADMIN') {
      throw new ForbiddenException('Hanya admin atau pemilik grup yang dapat menghapus pesan untuk semua orang');
    }

    // Clean up attachments in bounded batches
    await this.deleteConversationAttachmentsBounded(effectiveConversationId);

    // Permanently delete messages
    const deleteResult = await this.prisma.message.deleteMany({
      where: { conversationId: effectiveConversationId }
    });

    const purgedAt = new Date().toISOString();

    try {
      await this.prisma.conversationEvent.create({
        data: {
          conversationId: effectiveConversationId,
          eventType: 'CONVERSATION_PURGED',
          payload: JSON.stringify({
            purgedBy: userId,
            deletedCount: deleteResult.count,
            timestamp: purgedAt
          })
        }
      });
    } catch (_) {}

    if (this.redis) {
      try {
        await this.redis.del(`conversation:${effectiveConversationId}:messages`);
        await this.redis.del(`conversation:${effectiveConversationId}:lastMessage`);
        await this.redis.set(`conversation:${effectiveConversationId}:purgedAt`, purgedAt);
      } catch (_) {}
    }

    try {
      const publisher = this.redis?.getClient();
      if (publisher) {
        const members = await this.prisma.conversationMember.findMany({
          where: { conversationId: effectiveConversationId, leftAt: null },
          select: { userId: true }
        });
        const payload = JSON.stringify({
          type: 'CONVERSATION_PURGED',
          conversationId: effectiveConversationId,
          purgedBy: userId,
          timestamp: purgedAt
        });
        for (const m of members) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return {
      success: true,
      conversationId: effectiveConversationId,
      deletedCount: deleteResult.count,
      purgedAt
    };
  }

  /**
   * Deletes SeaweedFS blobs for a conversation in paginated, bounded-concurrency
   * batches (10 concurrent DELETEs per wave) to prevent socket exhaustion or OOM
   * spikes when purging large chats/groups with thousands of media files.
   */
  private async deleteConversationAttachmentsBounded(conversationId: string): Promise<void> {
    if (!this.seaweedFs) return;
    try {
      const PAGE_SIZE = 200;
      const CONCURRENCY = 10;
      let cursorId: string | undefined;

      for (let page = 0; page < 50; page++) {
        const attachments = await this.prisma.attachment.findMany({
          where: { message: { conversationId } },
          select: { id: true, blobId: true },
          orderBy: { id: 'asc' },
          take: PAGE_SIZE,
          ...(cursorId ? { cursor: { id: cursorId }, skip: 1 } : {})
        });

        if (attachments.length === 0) break;

        for (let i = 0; i < attachments.length; i += CONCURRENCY) {
          const wave = attachments.slice(i, i + CONCURRENCY);
          await Promise.allSettled(
            wave
              .filter((att) => Boolean(att.blobId))
              .map((att) => this.seaweedFs!.deleteBlob(att.blobId))
          );
        }

        if (attachments.length < PAGE_SIZE) break;
        cursorId = attachments[attachments.length - 1].id;
      }
    } catch (_) {}
  }

  async updateMemberPreferences(
    userId: string,
    conversationId: string,
    dto: UpdateConversationPreferencesDto
  ) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const updated = await (this.prisma.conversationMember as any).update({
      where: { id: member.id },
      data: {
        ...(dto.isPinned !== undefined ? { isPinned: dto.isPinned } : {}),
        ...(dto.isArchived !== undefined ? { isArchived: dto.isArchived } : {}),
        ...(dto.isLocked !== undefined ? { isLocked: dto.isLocked } : {}),
        ...(dto.isMuted !== undefined ? { isMuted: dto.isMuted } : {}),
        ...(dto.isFavorite !== undefined ? { isFavorite: dto.isFavorite } : {}),
        ...(dto.labels !== undefined ? { labels: dto.labels } : {}),
      }
    });

    return {
      success: true,
      conversationId,
      isPinned: updated.isPinned,
      isArchived: updated.isArchived,
      isLocked: updated.isLocked,
      isMuted: updated.isMuted,
      isFavorite: updated.isFavorite,
      labels: updated.labels
    };
  }

  async getOrCreateInviteLink(userId: string, conversationId: string, forceReset: boolean) {
    const [conv, member] = await Promise.all([
      this.prisma.conversation.findUnique({ where: { id: conversationId } }) as Promise<any>,
      this.prisma.conversationMember.findFirst({ where: { conversationId, userId, leftAt: null } })
    ]);
    if (!conv || conv.type !== 'GROUP') {
      throw new NotFoundException('Group not found');
    }
    if (!member) {
      throw new ForbiddenException('Not a member of this group');
    }
    if (forceReset && member.role !== 'OWNER' && member.role !== 'ADMIN') {
      throw new ForbiddenException('Only owner or admin can reset invite link');
    }

    let code = conv.inviteCode;
    if (!code || forceReset) {
      code = crypto.randomBytes(8).toString('hex');
      await (this.prisma.conversation as any).update({
        where: { id: conversationId },
        data: { inviteCode: code }
      });
    }

    const baseUrl = process.env.PORTAL_BASE_URL || 'https://laju.chat';
    return {
      success: true,
      inviteCode: code,
      inviteUrl: `${baseUrl}/join/${code}`
    };
  }

  async joinByInviteCode(userId: string, code: string) {
    const conv: any = await (this.prisma.conversation as any).findUnique({
      where: { inviteCode: code.trim() }
    });
    if (!conv || conv.type !== 'GROUP') {
      throw new NotFoundException('Tautan undangan grup tidak valid atau telah dicabut');
    }

    const existing = await this.prisma.conversationMember.findUnique({
      where: { conversationId_userId: { conversationId: conv.id, userId } }
    });
    if (existing && !existing.leftAt) {
      return { success: true, status: 'JOINED', conversationId: conv.id };
    }

    const perms = (conv.permissions && typeof conv.permissions === 'object') ? conv.permissions : {};
    if (perms.requireApprovalToJoin === true) {
      const req = await (this.prisma as any).groupJoinRequest.upsert({
        where: { conversationId_userId: { conversationId: conv.id, userId } },
        update: { status: 'PENDING', reviewedBy: null, reviewedAt: null },
        create: { conversationId: conv.id, userId, status: 'PENDING' }
      });
      return { success: true, status: 'PENDING_APPROVAL', requestId: req.id, conversationId: conv.id };
    }

    if (existing && existing.leftAt) {
      await this.prisma.conversationMember.update({
        where: { id: existing.id },
        data: { leftAt: null, role: 'MEMBER', joinedAt: new Date() }
      });
    } else {
      await this.prisma.conversationMember.create({
        data: { conversationId: conv.id, userId, role: 'MEMBER' }
      });
    }
    this.invalidateConversationMembersCache(conv.id);
    return { success: true, status: 'JOINED', conversationId: conv.id };
  }

  async listJoinRequests(userId: string, conversationId: string) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member || (member.role !== 'OWNER' && member.role !== 'ADMIN')) {
      throw new ForbiddenException('Only owner or admin can view join requests');
    }

    const requests = await (this.prisma as any).groupJoinRequest.findMany({
      where: { conversationId, status: 'PENDING' },
      orderBy: { createdAt: 'asc' },
      include: {
        user: { select: { id: true, username: true, avatarUrl: true } }
      }
    });
    return { requests };
  }

  async reviewJoinRequest(
    userId: string,
    conversationId: string,
    requestId: string,
    action: 'APPROVE' | 'REJECT'
  ) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member || (member.role !== 'OWNER' && member.role !== 'ADMIN')) {
      throw new ForbiddenException('Only owner or admin can review join requests');
    }

    const req = await (this.prisma as any).groupJoinRequest.findUnique({ where: { id: requestId } });
    if (!req || req.conversationId !== conversationId) {
      throw new NotFoundException('Join request not found');
    }

    const status = action === 'APPROVE' ? 'APPROVED' : 'REJECTED';
    await (this.prisma as any).groupJoinRequest.update({
      where: { id: requestId },
      data: { status, reviewedBy: userId, reviewedAt: new Date() }
    });

    if (action === 'APPROVE') {
      await this.prisma.conversationMember.upsert({
        where: { conversationId_userId: { conversationId, userId: req.userId } },
        update: { leftAt: null, role: 'MEMBER', joinedAt: new Date() },
        create: { conversationId, userId: req.userId, role: 'MEMBER' }
      });
      this.invalidateConversationMembersCache(conversationId);
    }

    return { success: true, status };
  }

  async listLiveLocations(userId: string, conversationId: string) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const sessions = await (this.prisma as any).liveLocationSession.findMany({
      where: {
        conversationId,
        stoppedAt: null,
        expiresAt: { gt: new Date() }
      },
      include: {
        user: { select: { id: true, username: true } }
      },
      orderBy: { updatedAt: 'desc' }
    });
    return { sessions };
  }

  async upsertLiveLocation(userId: string, conversationId: string, dto: LiveLocationUpdateDto) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const expiresAt = dto.expiresAt
      ? new Date(dto.expiresAt)
      : new Date(Date.now() + 60 * 60 * 1000);

    const session = await (this.prisma as any).liveLocationSession.upsert({
      where: { messageId: dto.messageId },
      update: {
        latitude: dto.latitude,
        longitude: dto.longitude,
        accuracy: dto.accuracy ?? undefined,
        stoppedAt: null,
      },
      create: {
        conversationId,
        messageId: dto.messageId,
        userId,
        latitude: dto.latitude,
        longitude: dto.longitude,
        accuracy: dto.accuracy ?? 15.0,
        expiresAt,
      }
    });

    try {
      const members = await this.prisma.conversationMember.findMany({
        where: { conversationId, leftAt: null },
        select: { userId: true }
      });
      const publisher = this.redis?.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'LIVE_LOCATION_UPDATED',
          conversationId,
          messageId: dto.messageId,
          userId,
          latitude: session.latitude,
          longitude: session.longitude,
          accuracy: session.accuracy,
          expiresAt: session.expiresAt,
          updatedAt: session.updatedAt
        });
        for (const m of members) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return { success: true, session };
  }

  async stopLiveLocation(userId: string, conversationId: string, messageId: string) {
    const existing = await (this.prisma as any).liveLocationSession.findUnique({
      where: { messageId }
    });
    if (existing && existing.userId !== userId) {
      throw new ForbiddenException('Cannot stop another user live location');
    }

    if (existing) {
      await (this.prisma as any).liveLocationSession.update({
        where: { messageId },
        data: { stoppedAt: new Date() }
      });
    }

    try {
      const members = await this.prisma.conversationMember.findMany({
        where: { conversationId, leftAt: null },
        select: { userId: true }
      });
      const publisher = this.redis?.getClient();
      if (publisher) {
        const payload = JSON.stringify({
          type: 'LIVE_LOCATION_STOPPED',
          conversationId,
          messageId,
          userId,
          stoppedAt: new Date().toISOString()
        });
        for (const m of members) {
          publisher.publish(`user:${m.userId}`, payload).catch(() => {});
        }
      }
    } catch (_) {}

    return { success: true, messageId };
  }
}

