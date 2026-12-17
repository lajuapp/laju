import { Test, TestingModule } from '@nestjs/testing';
import { ForbiddenException } from '@nestjs/common';
import { CallsService } from './calls.service';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';

describe('CallsService IDOR & authorization hardening', () => {
  let service: CallsService;
  let prisma: any;
  let redis: any;

  beforeEach(async () => {
    prisma = {
      call: {
        findUnique: jest.fn(),
        updateMany: jest.fn(),
      },
      callParticipant: {
        findFirst: jest.fn(),
        findMany: jest.fn(),
        updateMany: jest.fn(),
      },
      $transaction: jest.fn((cb) => (typeof cb === 'function' ? cb(prisma) : Promise.all(cb))),
    };

    redis = {
      get: jest.fn().mockResolvedValue(null),
      publish: jest.fn().mockResolvedValue(1),
      getClient: jest.fn().mockReturnValue(null),
    };

    const module: TestingModule = await Test.createTestingModule({
      providers: [
        CallsService,
        { provide: PrismaService, useValue: prisma },
        { provide: RedisService, useValue: redis },
      ],
    }).compile();

    service = module.get<CallsService>(CallsService);
  });

  afterEach(() => {
    service.onModuleDestroy();
  });

  it('forbids non-participants from reading call details & participant phone numbers', async () => {
    prisma.call.findUnique.mockResolvedValue({
      id: 'call-1',
      initiatorId: 'alice',
      state: 'CONNECTED',
      startedAt: new Date(),
      endedAt: null,
      participants: [
        { id: 'p1', userId: 'alice', state: 'CONNECTED', user: { id: 'alice', username: 'alice', phoneNumber: '+628111' } },
        { id: 'p2', userId: 'bob', state: 'CONNECTED', user: { id: 'bob', username: 'bob', phoneNumber: '+628222' } },
      ],
    });

    await expect(service.getCallById('eve', 'call-1')).rejects.toThrow(ForbiddenException);
  });

  it('forbids non-participants from rejecting someone else’s ringing call', async () => {
    prisma.callParticipant.findFirst.mockResolvedValue(null);

    await expect(service.rejectCall('eve', 'call-1')).rejects.toThrow(ForbiddenException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('forbids non-participants from ending someone else’s active call', async () => {
    prisma.call.findUnique.mockResolvedValue({
      id: 'call-1',
      initiatorId: 'alice',
      state: 'CONNECTED',
      participants: [{ userId: 'alice' }, { userId: 'bob' }],
    });

    await expect(service.endCall('eve', 'call-1')).rejects.toThrow(ForbiddenException);
    expect(prisma.$transaction).not.toHaveBeenCalled();
  });

  it('forbids non-participants from reading/draining live audio chunks or video frames', async () => {
    prisma.callParticipant.findMany.mockResolvedValue([
      { userId: 'alice' },
      { userId: 'bob' },
    ]);

    await service.pushAudioChunk('alice', 'call-1', 'dGVzdA==');
    await service.pushVideoFrame('alice', 'call-1', 'dmlkZW8=');

    await expect(service.getAudioChunks('eve', 'call-1')).rejects.toThrow(ForbiddenException);
    await expect(service.getVideoFrame('eve', 'call-1')).rejects.toThrow(ForbiddenException);

    // Legitimate participant Bob can still read Alice's undrained chunks & frame
    const bobAudio = await service.getAudioChunks('bob', 'call-1');
    const bobVideo = await service.getVideoFrame('bob', 'call-1');
    expect(bobAudio.chunks).toEqual(['dGVzdA==']);
    expect(bobVideo.frame).toBe('dmlkZW8=');
  });

  it('issues time-limited HMAC-SHA1 TURN credentials when TURN_SECRET & TURN_URLS are configured', () => {
    const prevSecret = process.env.TURN_SECRET;
    const prevUrls = process.env.TURN_URLS;
    try {
      process.env.TURN_SECRET = 'super_secret_turn_key';
      process.env.TURN_URLS = 'turn:turn.laju.chat:3478,turns:turn.laju.chat:5349';

      const result = service.getIceServers('user-alice');
      expect(result.mode).toBe('self-hosted-coturn');
      const turnEntry = result.iceServers.find((s) => Array.isArray(s.urls));
      expect(turnEntry).toBeDefined();
      expect(turnEntry!.username).toMatch(/^\d+:user-alice$/);
      expect(typeof turnEntry!.credential).toBe('string');
      expect(turnEntry!.credential.length).toBeGreaterThan(10);
    } finally {
      if (prevSecret === undefined) delete process.env.TURN_SECRET;
      else process.env.TURN_SECRET = prevSecret;
      if (prevUrls === undefined) delete process.env.TURN_URLS;
      else process.env.TURN_URLS = prevUrls;
    }
  });
});
