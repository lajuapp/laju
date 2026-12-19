import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { GroupPlansService } from './group-plans.service';
import { GroupPlanTypeDto } from './dto/group-plans.dto';

describe('GroupPlansService', () => {
  const createMocks = () => {
    const publish = jest.fn().mockResolvedValue(1);
    const prisma: any = {
      conversationMember: {
        findFirst: jest.fn().mockResolvedValue({ id: 'mem-1', role: 'OWNER', userId: 'u1' }),
        findMany: jest.fn().mockResolvedValue([{ userId: 'u1' }, { userId: 'u2' }]),
      },
      pinnedMessage: {
        findMany: jest.fn().mockResolvedValue([]),
        findUnique: jest.fn().mockResolvedValue(null),
        create: jest.fn().mockResolvedValue({ id: 'pin-1' }),
        deleteMany: jest.fn().mockResolvedValue({ count: 1 }),
      },
      message: {
        findFirst: jest.fn().mockResolvedValue({ id: 'msg-1' }),
        create: jest.fn().mockResolvedValue({
          id: 'msg-plan-1',
          clientMessageId: 'plan-1',
          ciphertext: '{}',
          nonce: 'group_plan_v1',
          messageType: 'TEXT',
          state: 'SENT',
          createdAt: new Date(),
          sequence: 1,
        }),
      },
      device: {
        findFirst: jest.fn().mockResolvedValue({ id: 'dev-1' }),
      },
      user: {
        findUnique: jest.fn().mockResolvedValue({ username: 'alice' }),
        findMany: jest.fn().mockResolvedValue([{ id: 'u1', username: 'alice' }]),
      },
      conversation: {
        findUnique: jest.fn().mockResolvedValue({ type: 'GROUP' }),
        update: jest.fn().mockResolvedValue({}),
      },
      groupPlan: {
        create: jest.fn().mockResolvedValue({
          id: 'plan-1',
          conversationId: 'conv-1',
          creatorId: 'u1',
          type: 'POLL',
          title: 'Makan siang?',
          description: null,
          dueAt: null,
        }),
        update: jest.fn().mockResolvedValue({}),
        findFirst: jest.fn(),
        findUnique: jest.fn().mockResolvedValue({
          id: 'plan-1',
          conversationId: 'conv-1',
          messageId: 'msg-plan-1',
          creatorId: 'u1',
          creator: { id: 'u1', username: 'alice', avatarUrl: null },
          type: 'POLL',
          title: 'Makan siang?',
          description: null,
          metadata: { allowMultiple: false, isAnonymous: false },
          status: 'ACTIVE',
          dueAt: null,
          reminderSentAt: null,
          createdAt: new Date(),
          updatedAt: new Date(),
          items: [
            { id: 'opt-1', label: 'Sate', position: 0, isDone: false, doneByUserId: null, doneAt: null, assigneeUserId: null, amount: null },
            { id: 'opt-2', label: 'Bakso', position: 1, isDone: false, doneByUserId: null, doneAt: null, assigneeUserId: null, amount: null },
          ],
          responses: [],
        }),
      },
      groupPlanResponse: {
        create: jest.fn().mockResolvedValue({}),
        createMany: jest.fn().mockResolvedValue({ count: 1 }),
        deleteMany: jest.fn().mockResolvedValue({ count: 0 }),
        findFirst: jest.fn(),
        findMany: jest.fn().mockResolvedValue([]),
        update: jest.fn().mockResolvedValue({}),
      },
      $transaction: jest.fn(async (cb: any) => cb(prisma)),
    };
    const redis: any = {
      getClient: () => ({ publish }),
    };
    const service = new GroupPlansService(prisma, redis);
    return { service, prisma, publish };
  };

  it('rejects non-members from listing pins', async () => {
    const { service, prisma } = createMocks();
    prisma.conversationMember.findFirst.mockResolvedValueOnce(null);
    await expect(service.listPins('outsider', 'conv-1')).rejects.toThrow(ForbiddenException);
  });

  it('pins a message and broadcasts MESSAGE_PINNED to conversation members', async () => {
    const { service, prisma, publish } = createMocks();
    const res = await service.pinMessage('u1', 'conv-1', 'msg-1');
    expect(res.success).toBe(true);
    expect(prisma.pinnedMessage.create).toHaveBeenCalledTimes(1);
    expect(publish).toHaveBeenCalledTimes(2);
  });

  it('rejects creating a poll with fewer than 2 options', async () => {
    const { service } = createMocks();
    await expect(
      service.createPlan('u1', 'dev-1', 'conv-1', {
        type: GroupPlanTypeDto.POLL,
        title: 'Satu pilihan',
        items: [{ label: 'A' }],
      })
    ).rejects.toThrow(BadRequestException);
  });

  it('creates a poll plan, posts chat card message, and broadcasts realtime events', async () => {
    const { service, prisma, publish } = createMocks();
    const res = await service.createPlan('u1', 'dev-1', 'conv-1', {
      type: GroupPlanTypeDto.POLL,
      title: 'Makan siang?',
      items: [{ label: 'Sate' }, { label: 'Bakso' }],
    });
    expect(res.plan?.id).toBe('plan-1');
    expect(prisma.message.create).toHaveBeenCalledTimes(1);
    expect(publish).toHaveBeenCalled();
  });

  it('rejects multiple vote options on single-choice poll', async () => {
    const { service, prisma } = createMocks();
    prisma.groupPlan.findFirst.mockResolvedValueOnce({
      id: 'plan-1',
      conversationId: 'conv-1',
      type: 'POLL',
      status: 'ACTIVE',
      dueAt: null,
      metadata: { allowMultiple: false },
      items: [{ id: 'opt-1' }, { id: 'opt-2' }],
    });

    await expect(
      service.votePoll('u1', 'conv-1', 'plan-1', { optionIds: ['opt-1', 'opt-2'] })
    ).rejects.toThrow(BadRequestException);
  });
});
