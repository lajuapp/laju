import {
  Injectable,
  ForbiddenException,
  NotFoundException,
  BadRequestException,
  Logger,
} from '@nestjs/common';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import {
  CreateGroupPlanDto,
  GroupPlanTypeDto,
  VotePollDto,
  AddChecklistItemDto,
  UpdateChecklistItemDto,
  EventRsvpDto,
  UpdateSplitStatusDto,
  CloseGroupPlanDto,
  ConvertPollToEventDto,
} from './dto/group-plans.dto';

const MAX_PINS_PER_CONVERSATION = 5;

@Injectable()
export class GroupPlansService {
  private readonly logger = new Logger(GroupPlansService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService
  ) {}

  private async verifyMember(userId: string, conversationId: string) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null },
      select: { id: true, role: true, userId: true },
    });
    if (!member) {
      throw new ForbiddenException('Anda bukan anggota percakapan ini');
    }
    return member;
  }

  private async getActiveMemberIds(conversationId: string): Promise<string[]> {
    const members = await this.prisma.conversationMember.findMany({
      where: { conversationId, leftAt: null },
      select: { userId: true },
    });
    return members.map((m) => m.userId);
  }

  private async broadcastToConversation(conversationId: string, event: Record<string, any>) {
    try {
      const memberIds = await this.getActiveMemberIds(conversationId);
      const serialized = JSON.stringify(event);
      const publisher = this.redis.getClient();
      if (!publisher) return;
      for (const uid of memberIds) {
        publisher.publish(`user:${uid}`, serialized).catch(() => {});
      }
    } catch (err: any) {
      this.logger.warn(`Failed to broadcast group plan event: ${err?.message || err}`);
    }
  }

  private async resolveSenderDeviceId(userId: string, tokenDeviceId?: string): Promise<string> {
    if (tokenDeviceId && tokenDeviceId.trim().length > 0) {
      const existing = await this.prisma.device.findFirst({
        where: { id: tokenDeviceId, userId },
        select: { id: true },
      });
      if (existing) return existing.id;
    }
    const fallback = await this.prisma.device.findFirst({
      where: { userId },
      orderBy: { createdAt: 'desc' },
      select: { id: true },
    });
    if (fallback) return fallback.id;

    const created = await this.prisma.device.create({
      data: {
        userId,
        deviceUuid: `auto-plan-${userId}-${Date.now()}`,
        platform: 'unknown',
        status: 'ACTIVE',
      },
      select: { id: true },
    });
    return created.id;
  }

  // ── Pinned Messages ────────────────────────────────────────────────────────

  async listPins(userId: string, conversationId: string) {
    await this.verifyMember(userId, conversationId);

    const pins = await this.prisma.pinnedMessage.findMany({
      where: { conversationId },
      orderBy: { pinnedAt: 'desc' },
      take: MAX_PINS_PER_CONVERSATION,
      include: {
        pinnedBy: { select: { id: true, username: true } },
        message: {
          select: {
            id: true,
            ciphertext: true,
            messageType: true,
            createdAt: true,
            senderUserId: true,
            senderUser: { select: { id: true, username: true } },
          },
        },
      },
    });

    return pins.map((p) => ({
      id: p.id,
      conversationId: p.conversationId,
      messageId: p.messageId,
      pinnedByUserId: p.pinnedByUserId,
      pinnedByUsername: p.pinnedBy?.username || 'Anggota',
      pinnedAt: p.pinnedAt,
      message: p.message
        ? {
            id: p.message.id,
            ciphertext: p.message.ciphertext,
            messageType: p.message.messageType,
            createdAt: p.message.createdAt,
            senderUserId: p.message.senderUserId,
            senderUsername: p.message.senderUser?.username || 'Anggota',
          }
        : null,
    }));
  }

  async pinMessage(userId: string, conversationId: string, messageId: string) {
    await this.verifyMember(userId, conversationId);

    const msg = await this.prisma.message.findFirst({
      where: { id: messageId, conversationId, deletedAt: null },
      select: { id: true },
    });
    if (!msg) {
      throw new NotFoundException('Pesan tidak ditemukan di percakapan ini');
    }

    const existing = await this.prisma.pinnedMessage.findUnique({
      where: { conversationId_messageId: { conversationId, messageId } },
    });

    if (!existing) {
      const currentPins = await this.prisma.pinnedMessage.findMany({
        where: { conversationId },
        orderBy: { pinnedAt: 'asc' },
        select: { id: true },
      });
      if (currentPins.length >= MAX_PINS_PER_CONVERSATION) {
        const toRemove = currentPins.slice(0, currentPins.length - MAX_PINS_PER_CONVERSATION + 1);
        await this.prisma.pinnedMessage.deleteMany({
          where: { id: { in: toRemove.map((r) => r.id) } },
        });
      }

      await this.prisma.pinnedMessage.create({
        data: {
          conversationId,
          messageId,
          pinnedByUserId: userId,
        },
      });
    } else {
      await this.prisma.pinnedMessage.update({
        where: { id: existing.id },
        data: { pinnedAt: new Date(), pinnedByUserId: userId },
      });
    }

    const pins = await this.listPins(userId, conversationId);
    await this.broadcastToConversation(conversationId, {
      type: 'MESSAGE_PINNED',
      conversationId,
      messageId,
      pinnedByUserId: userId,
      pins,
    });

    return { success: true, pins };
  }

  async unpinMessage(userId: string, conversationId: string, messageId: string) {
    await this.verifyMember(userId, conversationId);

    await this.prisma.pinnedMessage.deleteMany({
      where: { conversationId, messageId },
    });

    const pins = await this.listPins(userId, conversationId);
    await this.broadcastToConversation(conversationId, {
      type: 'MESSAGE_UNPINNED',
      conversationId,
      messageId,
      pins,
    });

    return { success: true, pins };
  }

  // ── Plan Hydration Helper ─────────────────────────────────────────────────

  private async hydratePlan(planId: string, viewerUserId: string) {
    const plan = await this.prisma.groupPlan.findUnique({
      where: { id: planId },
      include: {
        creator: { select: { id: true, username: true, avatarUrl: true } },
        items: { orderBy: [{ position: 'asc' }, { createdAt: 'asc' }] },
        responses: {
          include: {
            user: { select: { id: true, username: true, avatarUrl: true } },
          },
          orderBy: { createdAt: 'asc' },
        },
      },
    });
    if (!plan) return null;

    const meta = (plan.metadata && typeof plan.metadata === 'object' ? plan.metadata : {}) as Record<
      string,
      any
    >;
    const isAnonymous = meta.isAnonymous === true;
    const allowMultiple = meta.allowMultiple === true;

    // Resolve assignee usernames for checklist items if needed
    const assigneeIds = Array.from(
      new Set(
        plan.items
          .map((i) => i.assigneeUserId)
          .concat(plan.items.map((i) => i.doneByUserId))
          .filter((id): id is string => typeof id === 'string' && id.length > 0)
      )
    );
    const userMap = new Map<string, string>();
    if (assigneeIds.length > 0) {
      const users = await this.prisma.user.findMany({
        where: { id: { in: assigneeIds } },
        select: { id: true, username: true },
      });
      for (const u of users) userMap.set(u.id, u.username);
    }

    const totalPollVoters =
      plan.type === 'POLL'
        ? new Set(plan.responses.map((r) => r.userId)).size
        : 0;

    const items = plan.items.map((item) => {
      const itemVotes = plan.responses.filter((r) => r.itemId === item.id);
      return {
        id: item.id,
        label: item.label,
        position: item.position,
        isDone: item.isDone,
        doneByUserId: item.doneByUserId,
        doneByUsername: item.doneByUserId ? userMap.get(item.doneByUserId) || null : null,
        doneAt: item.doneAt,
        assigneeUserId: item.assigneeUserId,
        assigneeUsername: item.assigneeUserId ? userMap.get(item.assigneeUserId) || null : null,
        amount: item.amount,
        voteCount: itemVotes.length,
        votedByMe: itemVotes.some((v) => v.userId === viewerUserId),
        voters: isAnonymous
          ? []
          : itemVotes.map((v) => ({
              userId: v.userId,
              username: v.user?.username || 'Anggota',
            })),
      };
    });

    const myVoteOptionIds =
      plan.type === 'POLL'
        ? plan.responses.filter((r) => r.userId === viewerUserId && r.itemId).map((r) => r.itemId!)
        : [];

    const rsvpResponses = plan.type === 'EVENT' ? plan.responses : [];
    const rsvpSummary =
      plan.type === 'EVENT'
        ? {
            going: rsvpResponses
              .filter((r) => r.status === 'GOING')
              .map((r) => ({ userId: r.userId, username: r.user?.username || 'Anggota' })),
            maybe: rsvpResponses
              .filter((r) => r.status === 'MAYBE')
              .map((r) => ({ userId: r.userId, username: r.user?.username || 'Anggota' })),
            notGoing: rsvpResponses
              .filter((r) => r.status === 'NOT_GOING')
              .map((r) => ({ userId: r.userId, username: r.user?.username || 'Anggota' })),
            myStatus: rsvpResponses.find((r) => r.userId === viewerUserId)?.status || null,
          }
        : undefined;

    const splitParticipants =
      plan.type === 'SPLIT_BILL'
        ? plan.responses.map((r) => ({
            id: r.id,
            userId: r.userId,
            username: r.user?.username || 'Anggota',
            avatarUrl: r.user?.avatarUrl || null,
            amount: r.amount ?? 0,
            status: r.status, // UNPAID | PAID | CONFIRMED
            note: r.note,
            proofUrl: r.proofUrl,
            updatedAt: r.updatedAt,
          }))
        : undefined;

    const splitSummary =
      plan.type === 'SPLIT_BILL' && splitParticipants
        ? {
            totalAmount:
              typeof meta.totalAmount === 'number'
                ? meta.totalAmount
                : splitParticipants.reduce((acc, p) => acc + p.amount, 0),
            paymentInfo: meta.paymentInfo || null,
            paidCount: splitParticipants.filter((p) => p.status === 'PAID' || p.status === 'CONFIRMED')
              .length,
            confirmedCount: splitParticipants.filter((p) => p.status === 'CONFIRMED').length,
            totalParticipants: splitParticipants.length,
            collectedAmount: splitParticipants
              .filter((p) => p.status === 'CONFIRMED')
              .reduce((acc, p) => acc + p.amount, 0),
          }
        : undefined;

    const checklistSummary =
      plan.type === 'CHECKLIST'
        ? {
            doneCount: items.filter((i) => i.isDone).length,
            totalCount: items.length,
          }
        : undefined;

    return {
      id: plan.id,
      conversationId: plan.conversationId,
      messageId: plan.messageId,
      creatorId: plan.creatorId,
      creatorUsername: plan.creator?.username || 'Anggota',
      type: plan.type,
      title: plan.title,
      description: plan.description,
      status: plan.status,
      dueAt: plan.dueAt,
      reminderSentAt: plan.reminderSentAt,
      createdAt: plan.createdAt,
      updatedAt: plan.updatedAt,
      metadata: {
        allowMultiple,
        isAnonymous,
        location: meta.location || null,
        latitude: typeof meta.latitude === 'number' ? meta.latitude : null,
        longitude: typeof meta.longitude === 'number' ? meta.longitude : null,
        totalAmount: meta.totalAmount ?? null,
        paymentInfo: meta.paymentInfo || null,
        sourcePollId: meta.sourcePollId || null,
      },
      items,
      totalVoters: totalPollVoters,
      myVoteOptionIds,
      checklistSummary,
      rsvpSummary,
      splitParticipants,
      splitSummary,
    };
  }

  private async broadcastPlanUpdate(conversationId: string, planId: string, eventType = 'GROUP_PLAN_UPDATED') {
    const plan = await this.hydratePlan(planId, '');
    if (!plan) return;
    await this.broadcastToConversation(conversationId, {
      type: eventType,
      conversationId,
      planId,
      plan,
    });
  }

  // ── CRUD & Actions ────────────────────────────────────────────────────────

  async listPlans(userId: string, conversationId: string, type?: string, status?: string) {
    await this.verifyMember(userId, conversationId);

    const where: any = { conversationId };
    if (type && ['POLL', 'CHECKLIST', 'EVENT', 'SPLIT_BILL'].includes(type.toUpperCase())) {
      where.type = type.toUpperCase();
    }
    if (status && ['ACTIVE', 'CLOSED', 'COMPLETED', 'CANCELLED'].includes(status.toUpperCase())) {
      where.status = status.toUpperCase();
    }

    const plans = await this.prisma.groupPlan.findMany({
      where,
      orderBy: [{ status: 'asc' }, { createdAt: 'desc' }],
      take: 50,
      select: { id: true },
    });

    const hydrated = await Promise.all(plans.map((p) => this.hydratePlan(p.id, userId)));
    return hydrated.filter(Boolean);
  }

  async getPlan(userId: string, conversationId: string, planId: string) {
    await this.verifyMember(userId, conversationId);
    const existing = await this.prisma.groupPlan.findFirst({
      where: { id: planId, conversationId },
      select: { id: true },
    });
    if (!existing) {
      throw new NotFoundException('Rencana grup tidak ditemukan');
    }
    return this.hydratePlan(planId, userId);
  }

  async createPlan(
    userId: string,
    deviceId: string | undefined,
    conversationId: string,
    dto: CreateGroupPlanDto
  ) {
    await this.verifyMember(userId, conversationId);

    const title = (dto.title || '').trim();
    if (!title) {
      throw new BadRequestException('Judul rencana wajib diisi');
    }

    let dueAt: Date | null = null;
    if (dto.dueAt) {
      const parsed = new Date(dto.dueAt);
      if (isNaN(parsed.getTime())) {
        throw new BadRequestException('Format tanggal/waktu tidak valid');
      }
      dueAt = parsed;
    }

    if (dto.type === GroupPlanTypeDto.POLL) {
      const validItems = (dto.items || []).filter((i) => i.label && i.label.trim().length > 0);
      if (validItems.length < 2) {
        throw new BadRequestException('Polling minimal memiliki 2 pilihan');
      }
    }

    if (dto.type === GroupPlanTypeDto.EVENT && !dueAt) {
      throw new BadRequestException('Acara wajib memiliki tanggal & waktu pelaksanaan');
    }

    // Prepare split bill participants
    let resolvedSplitParticipants: Array<{ userId: string; amount: number }> = [];
    let resolvedTotalAmount = dto.totalAmount ?? 0;

    if (dto.type === GroupPlanTypeDto.SPLIT_BILL) {
      if (dto.participants && dto.participants.length > 0) {
        resolvedSplitParticipants = dto.participants.map((p) => ({
          userId: p.userId,
          amount: Math.max(0, Math.round(p.amount)),
        }));
        if (resolvedTotalAmount <= 0) {
          resolvedTotalAmount = resolvedSplitParticipants.reduce((acc, p) => acc + p.amount, 0);
        }
      } else {
        const rawIds =
          dto.participantUserIds && dto.participantUserIds.length > 0
            ? Array.from(new Set(dto.participantUserIds))
            : await this.getActiveMemberIds(conversationId);
        if (rawIds.length === 0) {
          throw new BadRequestException('Minimal 1 anggota harus dipilih untuk patungan');
        }
        if (resolvedTotalAmount <= 0) {
          throw new BadRequestException('Total nominal patungan harus lebih dari 0');
        }
        const perPerson = Math.ceil(resolvedTotalAmount / rawIds.length);
        resolvedSplitParticipants = rawIds.map((uid) => ({ userId: uid, amount: perPerson }));
      }
    }

    const senderDeviceId = await this.resolveSenderDeviceId(userId, deviceId);
    const senderUser = await this.prisma.user.findUnique({
      where: { id: userId },
      select: { username: true },
    });
    const senderName = senderUser?.username || 'Anggota';

    const metadata: Record<string, any> = {};
    if (dto.type === GroupPlanTypeDto.POLL) {
      metadata.allowMultiple = dto.allowMultiple === true;
      metadata.isAnonymous = dto.isAnonymous === true;
    } else if (dto.type === GroupPlanTypeDto.EVENT) {
      if (dto.location) metadata.location = dto.location.trim();
      if (typeof dto.latitude === 'number') metadata.latitude = dto.latitude;
      if (typeof dto.longitude === 'number') metadata.longitude = dto.longitude;
    } else if (dto.type === GroupPlanTypeDto.SPLIT_BILL) {
      metadata.totalAmount = resolvedTotalAmount;
      if (dto.paymentInfo) metadata.paymentInfo = dto.paymentInfo.trim();
    }

    const createdPlan = await this.prisma.groupPlan.create({
      data: {
        conversationId,
        creatorId: userId,
        type: dto.type,
        title,
        description: dto.description?.trim() || null,
        metadata,
        status: 'ACTIVE',
        dueAt,
        items:
          dto.items && dto.items.length > 0
            ? {
                create: dto.items
                  .filter((i) => i.label && i.label.trim().length > 0)
                  .map((item, idx) => ({
                    label: item.label.trim(),
                    position: idx,
                    assigneeUserId: item.assigneeUserId || null,
                    amount: item.amount ?? null,
                  })),
              }
            : undefined,
      },
    });

    // Seed initial responses for EVENT (creator = GOING) and SPLIT_BILL (all participants)
    if (dto.type === GroupPlanTypeDto.EVENT) {
      await this.prisma.groupPlanResponse.create({
        data: {
          planId: createdPlan.id,
          userId,
          status: 'GOING',
        },
      });
    } else if (dto.type === GroupPlanTypeDto.SPLIT_BILL && resolvedSplitParticipants.length > 0) {
      await this.prisma.groupPlanResponse.createMany({
        data: resolvedSplitParticipants.map((p) => ({
          planId: createdPlan.id,
          userId: p.userId,
          status: p.userId === userId ? 'CONFIRMED' : 'UNPAID',
          amount: p.amount,
        })),
      });
    }

    // Create interactive message bubble in conversation referencing this planId
    const clientMessageId = `plan-${createdPlan.id}-${crypto.randomBytes(4).toString('hex')}`;
    const cardPayload = JSON.stringify({
      type: 'group_plan',
      planId: createdPlan.id,
      planType: createdPlan.type,
      title: createdPlan.title,
      description: createdPlan.description,
      dueAt: createdPlan.dueAt?.toISOString() || null,
    });

    const msg = await this.prisma.$transaction(async (tx) => {
      const m = await tx.message.create({
        data: {
          conversationId,
          senderUserId: userId,
          senderDeviceId,
          clientMessageId,
          ciphertext: cardPayload,
          nonce: 'group_plan_v1',
          messageType: 'TEXT',
          state: 'SENT',
        },
      });
      await tx.groupPlan.update({
        where: { id: createdPlan.id },
        data: { messageId: m.id },
      });
      await tx.conversation.update({
        where: { id: conversationId },
        data: { updatedAt: new Date() },
      });
      return m;
    });

    const hydrated = await this.hydratePlan(createdPlan.id, userId);

    // Broadcast NEW_MESSAGE + GROUP_PLAN_CREATED to all members
    const typeLabel =
      createdPlan.type === 'POLL'
        ? '📊 Polling'
        : createdPlan.type === 'CHECKLIST'
          ? '✅ Checklist'
          : createdPlan.type === 'EVENT'
            ? '📅 Acara'
            : '💸 Patungan';

    const conv = await this.prisma.conversation.findUnique({
      where: { id: conversationId },
      select: { type: true },
    });

    const memberIds = await this.getActiveMemberIds(conversationId);
    const publisher = this.redis.getClient();
    const baseMsgPayload = {
      conversationId,
      isGroup: conv?.type === 'GROUP',
      senderName,
      preview: `${typeLabel}: ${createdPlan.title}`,
      messageId: msg.id,
      message: {
        id: msg.id,
        clientMessageId: msg.clientMessageId,
        conversationId,
        senderUserId: userId,
        senderDeviceId,
        ciphertext: msg.ciphertext,
        nonce: msg.nonce,
        messageType: msg.messageType,
        state: msg.state,
        createdAt: msg.createdAt,
        sequence: msg.sequence,
        senderUser: { id: userId, username: senderName },
      },
      plan: hydrated,
    };

    if (publisher) {
      for (const uid of memberIds) {
        const wsType = uid === userId ? 'MESSAGE_SYNC' : 'NEW_MESSAGE';
        publisher
          .publish(
            `user:${uid}`,
            JSON.stringify({
              ...baseMsgPayload,
              type: wsType,
              isSilent: uid === userId,
            })
          )
          .catch(() => {});
        publisher
          .publish(
            `user:${uid}`,
            JSON.stringify({
              type: 'GROUP_PLAN_CREATED',
              conversationId,
              planId: createdPlan.id,
              plan: hydrated,
            })
          )
          .catch(() => {});
      }
    }

    return { plan: hydrated, message: baseMsgPayload.message };
  }

  async votePoll(userId: string, conversationId: string, planId: string, dto: VotePollDto) {
    await this.verifyMember(userId, conversationId);

    const plan = await this.prisma.groupPlan.findFirst({
      where: { id: planId, conversationId, type: 'POLL' },
      include: { items: { select: { id: true } } },
    });
    if (!plan) throw new NotFoundException('Polling tidak ditemukan');
    if (plan.status !== 'ACTIVE') {
      throw new BadRequestException('Polling ini sudah ditutup');
    }
    if (plan.dueAt && plan.dueAt.getTime() < Date.now()) {
      throw new BadRequestException('Batas waktu polling sudah berakhir');
    }

    const meta = (plan.metadata && typeof plan.metadata === 'object' ? plan.metadata : {}) as Record<
      string,
      any
    >;
    const allowMultiple = meta.allowMultiple === true;
    const validItemIds = new Set(plan.items.map((i) => i.id));
    const uniqueSelected = Array.from(new Set(dto.optionIds || [])).filter((id) =>
      validItemIds.has(id)
    );

    if (!allowMultiple && uniqueSelected.length > 1) {
      throw new BadRequestException('Polling ini hanya mengizinkan 1 pilihan');
    }

    await this.prisma.$transaction(async (tx) => {
      await tx.groupPlanResponse.deleteMany({
        where: { planId, userId },
      });
      if (uniqueSelected.length > 0) {
        await tx.groupPlanResponse.createMany({
          data: uniqueSelected.map((itemId) => ({
            planId,
            itemId,
            userId,
            status: 'VOTED',
          })),
        });
      }
    });

    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async addChecklistItem(
    userId: string,
    conversationId: string,
    planId: string,
    dto: AddChecklistItemDto
  ) {
    await this.verifyMember(userId, conversationId);

    const plan = await this.prisma.groupPlan.findFirst({
      where: { id: planId, conversationId, type: 'CHECKLIST' },
      include: { items: { select: { position: true } } },
    });
    if (!plan) throw new NotFoundException('Checklist tidak ditemukan');
    if (plan.status === 'CANCELLED') {
      throw new BadRequestException('Checklist sudah dibatalkan');
    }

    const label = (dto.label || '').trim();
    if (!label) throw new BadRequestException('Nama tugas wajib diisi');

    const maxPos = plan.items.reduce((m, i) => Math.max(m, i.position), -1);
    await this.prisma.groupPlanItem.create({
      data: {
        planId,
        label,
        position: maxPos + 1,
        assigneeUserId: dto.assigneeUserId || null,
      },
    });

    if (plan.status === 'COMPLETED') {
      await this.prisma.groupPlan.update({
        where: { id: planId },
        data: { status: 'ACTIVE' },
      });
    }

    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async updateChecklistItem(
    userId: string,
    conversationId: string,
    planId: string,
    itemId: string,
    dto: UpdateChecklistItemDto
  ) {
    await this.verifyMember(userId, conversationId);

    const item = await this.prisma.groupPlanItem.findFirst({
      where: { id: itemId, planId, plan: { conversationId, type: 'CHECKLIST' } },
    });
    if (!item) throw new NotFoundException('Item checklist tidak ditemukan');

    const updateData: any = {};
    if (typeof dto.isDone === 'boolean') {
      updateData.isDone = dto.isDone;
      updateData.doneByUserId = dto.isDone ? userId : null;
      updateData.doneAt = dto.isDone ? new Date() : null;
    }
    if (typeof dto.label === 'string' && dto.label.trim().length > 0) {
      updateData.label = dto.label.trim();
    }
    if (dto.assigneeUserId !== undefined) {
      updateData.assigneeUserId = dto.assigneeUserId || null;
    }

    await this.prisma.groupPlanItem.update({
      where: { id: itemId },
      data: updateData,
    });

    // Auto-sync COMPLETED / ACTIVE status based on item completion
    const allItems = await this.prisma.groupPlanItem.findMany({
      where: { planId },
      select: { isDone: true },
    });
    if (allItems.length > 0) {
      const allDone = allItems.every((i) => i.isDone);
      await this.prisma.groupPlan.update({
        where: { id: planId },
        data: { status: allDone ? 'COMPLETED' : 'ACTIVE' },
      });
    }

    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async deleteChecklistItem(
    userId: string,
    conversationId: string,
    planId: string,
    itemId: string
  ) {
    await this.verifyMember(userId, conversationId);

    const item = await this.prisma.groupPlanItem.findFirst({
      where: { id: itemId, planId, plan: { conversationId, type: 'CHECKLIST' } },
    });
    if (!item) throw new NotFoundException('Item checklist tidak ditemukan');

    await this.prisma.groupPlanItem.delete({ where: { id: itemId } });
    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async rsvpEvent(userId: string, conversationId: string, planId: string, dto: EventRsvpDto) {
    await this.verifyMember(userId, conversationId);

    const plan = await this.prisma.groupPlan.findFirst({
      where: { id: planId, conversationId, type: 'EVENT' },
    });
    if (!plan) throw new NotFoundException('Acara tidak ditemukan');
    if (plan.status === 'CANCELLED') {
      throw new BadRequestException('Acara ini sudah dibatalkan');
    }

    const existing = await this.prisma.groupPlanResponse.findFirst({
      where: { planId, userId, itemId: null },
    });
    if (existing) {
      await this.prisma.groupPlanResponse.update({
        where: { id: existing.id },
        data: { status: dto.status },
      });
    } else {
      await this.prisma.groupPlanResponse.create({
        data: {
          planId,
          userId,
          status: dto.status,
        },
      });
    }

    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async updateSplitStatus(
    userId: string,
    conversationId: string,
    planId: string,
    dto: UpdateSplitStatusDto
  ) {
    const member = await this.verifyMember(userId, conversationId);

    const plan = await this.prisma.groupPlan.findFirst({
      where: { id: planId, conversationId, type: 'SPLIT_BILL' },
    });
    if (!plan) throw new NotFoundException('Patungan tidak ditemukan');

    const targetUserId = dto.targetUserId || userId;
    const isAdminOrCreator =
      plan.creatorId === userId || member.role === 'OWNER' || member.role === 'ADMIN';

    if (targetUserId !== userId && !isAdminOrCreator) {
      throw new ForbiddenException('Hanya pembuat patungan/admin yang dapat mengubah status anggota lain');
    }
    if (dto.status === 'CONFIRMED' && !isAdminOrCreator) {
      throw new ForbiddenException('Hanya pembuat patungan/admin yang dapat mengonfirmasi lunas');
    }

    const share = await this.prisma.groupPlanResponse.findFirst({
      where: { planId, userId: targetUserId, itemId: null },
    });
    if (!share) {
      throw new NotFoundException('Anggota tidak terdaftar dalam patungan ini');
    }

    await this.prisma.groupPlanResponse.update({
      where: { id: share.id },
      data: {
        status: dto.status,
        note: dto.note !== undefined ? dto.note : share.note,
        proofUrl: dto.proofUrl !== undefined ? dto.proofUrl : share.proofUrl,
      },
    });

    const allShares = await this.prisma.groupPlanResponse.findMany({
      where: { planId, itemId: null },
      select: { status: true },
    });
    if (allShares.length > 0) {
      const allConfirmed = allShares.every((s) => s.status === 'CONFIRMED');
      await this.prisma.groupPlan.update({
        where: { id: planId },
        data: { status: allConfirmed ? 'COMPLETED' : 'ACTIVE' },
      });
    }

    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async closePlan(
    userId: string,
    conversationId: string,
    planId: string,
    dto: CloseGroupPlanDto
  ) {
    const member = await this.verifyMember(userId, conversationId);
    const plan = await this.prisma.groupPlan.findFirst({
      where: { id: planId, conversationId },
    });
    if (!plan) throw new NotFoundException('Rencana grup tidak ditemukan');

    const isAllowed =
      plan.creatorId === userId || member.role === 'OWNER' || member.role === 'ADMIN';
    if (!isAllowed) {
      throw new ForbiddenException('Hanya pembuat rencana atau admin grup yang dapat mengubah status');
    }

    const nextStatus = dto.status || 'CLOSED';
    await this.prisma.groupPlan.update({
      where: { id: planId },
      data: { status: nextStatus },
    });

    await this.broadcastPlanUpdate(conversationId, planId);
    return this.hydratePlan(planId, userId);
  }

  async convertPollToEvent(
    userId: string,
    deviceId: string | undefined,
    conversationId: string,
    planId: string,
    dto: ConvertPollToEventDto
  ) {
    await this.verifyMember(userId, conversationId);
    const poll = await this.hydratePlan(planId, userId);
    if (!poll || poll.conversationId !== conversationId || poll.type !== 'POLL') {
      throw new NotFoundException('Polling tidak ditemukan');
    }

    const sortedItems = [...poll.items].sort((a, b) => b.voteCount - a.voteCount);
    const winner = sortedItems[0];
    const eventTitle =
      dto.title?.trim() ||
      (winner ? `${poll.title}: ${winner.label}` : poll.title);

    // Default to tomorrow at 19:00 if caller did not specify dueAt
    const defaultDue = new Date(Date.now() + 24 * 60 * 60 * 1000);
    defaultDue.setMinutes(0, 0, 0);

    const created = await this.createPlan(userId, deviceId, conversationId, {
      type: GroupPlanTypeDto.EVENT,
      title: eventTitle,
      description: `Dibuat dari hasil polling "${poll.title}"`,
      dueAt: dto.dueAt || defaultDue.toISOString(),
      location: dto.location || winner?.label,
    });

    // Close source poll automatically if still active
    if (poll.status === 'ACTIVE') {
      await this.prisma.groupPlan.update({
        where: { id: planId },
        data: { status: 'CLOSED' },
      });
      await this.broadcastPlanUpdate(conversationId, planId);
    }

    return created;
  }
}
