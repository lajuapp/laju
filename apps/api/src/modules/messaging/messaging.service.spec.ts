import { Test, TestingModule } from '@nestjs/testing';
import { MessagingService } from './messaging.service';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { MessageType } from '@secure-messenger/shared-types';

describe('MessagingService', () => {
  let service: MessagingService;
  let prisma: any;

  beforeEach(async () => {
    prisma = {
      conversationMember: {
        findFirst: jest.fn()
      },
      conversation: {
        update: jest.fn().mockResolvedValue({ id: 'conv1' })
      },
      message: {
        findUnique: jest.fn(),
        create: jest.fn(),
        update: jest.fn()
      },
      conversationEvent: {
        create: jest.fn()
      },
      device: {
        findFirst: jest.fn().mockResolvedValue({ id: 'dev1', userId: 'user1', status: 'ACTIVE' }),
        create: jest.fn().mockResolvedValue({ id: 'dev1', userId: 'user1', status: 'ACTIVE' }),
        update: jest.fn().mockResolvedValue({ id: 'dev1', userId: 'user1', status: 'ACTIVE' })
      },
      outboxEvent: {
        create: jest.fn()
      },
      scheduledMessage: {
        findUnique: jest.fn(),
        findMany: jest.fn().mockResolvedValue([]),
        count: jest.fn().mockResolvedValue(0),
        create: jest.fn(),
        update: jest.fn(),
        updateMany: jest.fn().mockResolvedValue({ count: 1 })
      },
      $transaction: jest.fn((cb) => cb(prisma))
    };

    const module: TestingModule = await Test.createTestingModule({
      providers: [
        MessagingService,
        { provide: PrismaService, useValue: prisma }
      ]
    }).compile();

    service = module.get<MessagingService>(MessagingService);
  });

  it('should reject if user is not a conversation member', async () => {
    prisma.conversationMember.findFirst.mockResolvedValue(null);

    await expect(
      service.sendMessage('user1', 'dev1', 'conv1', {
        clientMessageId: 'msg-1',
        ciphertext: 'enc-data',
        nonce: 'nonce-123'
      })
    ).rejects.toThrow(ForbiddenException);
  });

  it('should return existing message if clientMessageId already exists (idempotency)', async () => {
    prisma.conversationMember.findFirst.mockResolvedValue({ id: 'mem1', userId: 'user1' });
    const existingMsg = {
      id: 'existing-id',
      clientMessageId: 'msg-1',
      senderDeviceId: 'dev1',
      ciphertext: 'enc-data'
    };
    prisma.message.findUnique.mockResolvedValue(existingMsg);

    const result = await service.sendMessage('user1', 'dev1', 'conv1', {
      clientMessageId: 'msg-1',
      ciphertext: 'enc-data',
      nonce: 'nonce-123'
    });

    expect(result).toBe(existingMsg);
    expect(prisma.message.create).not.toHaveBeenCalled();
    expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
  });

  it('should atomically create message, conversation_event, and update conversation in transaction', async () => {
    prisma.conversationMember.findFirst.mockResolvedValue({ id: 'mem1', userId: 'user1' });
    prisma.message.findUnique.mockResolvedValue(null);

    const createdMsg = {
      id: 'msg-uuid',
      conversationId: 'conv1',
      sequence: 1,
      ciphertext: 'enc-data',
      nonce: 'nonce-123',
      messageType: MessageType.TEXT,
      createdAt: new Date()
    };
    prisma.message.create.mockResolvedValue(createdMsg);

    const createdConvEvent = { id: 'evt-uuid' };
    prisma.conversationEvent.create.mockResolvedValue(createdConvEvent);

    const result = await service.sendMessage('user1', 'dev1', 'conv1', {
      clientMessageId: 'msg-unique-123',
      ciphertext: 'enc-data',
      nonce: 'nonce-123'
    });

    expect(result).toBe(createdMsg);
    expect(prisma.$transaction).toHaveBeenCalled();
    expect(prisma.message.create).toHaveBeenCalled();
    expect(prisma.conversationEvent.create).toHaveBeenCalled();
    expect(prisma.conversation.update).toHaveBeenCalled();
    expect(prisma.outboxEvent.create).not.toHaveBeenCalled();
  });

  it('should schedule a future E2EE message (including attachments)', async () => {
    prisma.conversationMember.findFirst.mockResolvedValue({ id: 'mem1', userId: 'user1' });
    prisma.scheduledMessage.findUnique.mockResolvedValue(null);
    prisma.scheduledMessage.count.mockResolvedValue(0);

    const futureIso = new Date(Date.now() + 10 * 60 * 1000).toISOString();
    const createdScheduled = {
      id: 'sched-1',
      conversationId: 'conv1',
      senderUserId: 'user1',
      senderDeviceId: 'dev1',
      clientMessageId: 'sched-client-1',
      ciphertext: 'enc-attachment-json',
      nonce: 'nonce-abc',
      messageType: MessageType.ATTACHMENT,
      scheduledAt: new Date(futureIso),
      status: 'PENDING'
    };
    prisma.scheduledMessage.create.mockResolvedValue(createdScheduled);

    const res = await service.scheduleMessage('user1', 'dev1', 'conv1', {
      clientMessageId: 'sched-client-1',
      ciphertext: 'enc-attachment-json',
      nonce: 'nonce-abc',
      messageType: MessageType.ATTACHMENT,
      scheduledAt: futureIso
    });

    expect(res).toBe(createdScheduled);
    expect(prisma.scheduledMessage.create).toHaveBeenCalledTimes(1);
  });

  it('should reject scheduling a message in the past', async () => {
    prisma.conversationMember.findFirst.mockResolvedValue({ id: 'mem1', userId: 'user1' });
    const pastIso = new Date(Date.now() - 60 * 1000).toISOString();

    await expect(
      service.scheduleMessage('user1', 'dev1', 'conv1', {
        clientMessageId: 'sched-past',
        ciphertext: 'enc-data',
        nonce: 'nonce-123',
        scheduledAt: pastIso
      })
    ).rejects.toThrow(BadRequestException);
  });

  it('should atomically claim and dispatch due scheduled messages', async () => {
    const dueRow = {
      id: 'sched-due-1',
      conversationId: 'conv1',
      senderUserId: 'user1',
      senderDeviceId: 'dev1',
      clientMessageId: 'sched-client-due',
      ciphertext: 'enc-data',
      nonce: 'nonce-due',
      messageType: MessageType.TEXT,
      expiresInSeconds: null,
      scheduledAt: new Date(Date.now() - 5000),
      status: 'PENDING'
    };
    prisma.scheduledMessage.findMany.mockResolvedValue([dueRow]);
    prisma.scheduledMessage.updateMany.mockResolvedValue({ count: 1 });
    prisma.conversationMember.findFirst.mockResolvedValue({ id: 'mem1', userId: 'user1' });
    prisma.message.findUnique.mockResolvedValue(null);
    prisma.message.create.mockResolvedValue({
      id: 'sent-msg-1',
      conversationId: 'conv1',
      sequence: 2,
      ciphertext: 'enc-data',
      nonce: 'nonce-due',
      messageType: MessageType.TEXT,
      createdAt: new Date()
    });
    prisma.conversationEvent.create.mockResolvedValue({ id: 'evt-2' });
    prisma.scheduledMessage.update.mockResolvedValue({ ...dueRow, status: 'SENT', sentMessageId: 'sent-msg-1' });

    const dispatched = await service.processDueScheduledMessages();
    expect(dispatched).toBe(1);
    expect(prisma.message.create).toHaveBeenCalledTimes(1);
    expect(prisma.scheduledMessage.update).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { id: 'sched-due-1' },
        data: expect.objectContaining({ status: 'SENT', sentMessageId: 'sent-msg-1' })
      })
    );
  });
});
