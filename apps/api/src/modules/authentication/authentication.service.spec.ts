import { Test, TestingModule } from '@nestjs/testing';
import { JwtService } from '@nestjs/jwt';
import { ConfigService } from '@nestjs/config';
import { ForbiddenException, UnauthorizedException } from '@nestjs/common';
import { AuthenticationService } from './authentication.service';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';

describe('AuthenticationService security hardening', () => {
  let service: AuthenticationService;
  let prisma: any;
  let jwtService: any;
  let configService: any;
  let redisService: any;

  beforeEach(async () => {
    prisma = {
      user: {
        findUnique: jest.fn(),
        findFirst: jest.fn(),
        update: jest.fn(),
      },
      device: {
        findUnique: jest.fn(),
        findMany: jest.fn().mockResolvedValue([]),
        create: jest.fn(),
        update: jest.fn(),
        updateMany: jest.fn(),
      },
      session: {
        findMany: jest.fn().mockResolvedValue([]),
        create: jest.fn(),
        deleteMany: jest.fn(),
      },
      otpCode: {
        findFirst: jest.fn(),
        updateMany: jest.fn(),
      },
      deviceTransferRequest: {
        findUnique: jest.fn(),
        update: jest.fn(),
        updateMany: jest.fn(),
      },
      securityEvent: {
        create: jest.fn(),
      },
      $transaction: jest.fn((cb) => (typeof cb === 'function' ? cb(prisma) : Promise.all(cb))),
    };

    jwtService = {
      sign: jest.fn().mockReturnValue('signed_jwt_token_12345678901234567890123456789012'),
      verify: jest.fn(),
    };

    configService = {
      get: jest.fn((key: string) => {
        if (key === 'JWT_SECRET') return 'test-secret';
        if (key === 'JWT_EXPIRES_IN') return '7d';
        return undefined;
      }),
    };

    redisService = {
      getClient: jest.fn().mockReturnValue(null),
      del: jest.fn().mockResolvedValue(1),
      publish: jest.fn().mockResolvedValue(1),
    };

    const module: TestingModule = await Test.createTestingModule({
      providers: [
        AuthenticationService,
        { provide: PrismaService, useValue: prisma },
        { provide: JwtService, useValue: jwtService },
        { provide: ConfigService, useValue: configService },
        { provide: RedisService, useValue: redisService },
      ],
    }).compile();

    service = module.get<AuthenticationService>(AuthenticationService);
  });

  it('rejects cross-user device hijack in refreshDevice', async () => {
    prisma.user.findUnique.mockResolvedValue({ id: 'user-a', status: 'ACTIVE' });
    prisma.device.findUnique.mockResolvedValue({
      id: 'dev-b',
      deviceUuid: 'uuid-b',
      userId: 'user-b',
      status: 'ACTIVE',
    });

    await expect(service.refreshDevice('user-a', 'uuid-b')).rejects.toThrow(ForbiddenException);
    expect(prisma.device.update).not.toHaveBeenCalled();
  });

  it('consumes APPROVED transfer ticket atomically once and blocks replay', async () => {
    const approvedAt = new Date();
    prisma.deviceTransferRequest.findUnique.mockResolvedValue({
      id: 'req-1',
      userId: 'u-1',
      status: 'APPROVED',
      approvedAt,
      expiresAt: new Date(Date.now() + 60_000),
      targetDeviceUuid: 'new-uuid',
      targetDeviceName: 'New Phone',
      targetPlatform: 'android',
      user: { id: 'u-1', username: 'alice', identityPublicKey: 'pub', status: 'ACTIVE' },
    });
    prisma.deviceTransferRequest.updateMany
      .mockResolvedValueOnce({ count: 1 })
      .mockResolvedValueOnce({ count: 0 });
    prisma.device.findUnique.mockResolvedValue(null);
    prisma.device.create.mockResolvedValue({
      id: 'dev-new',
      deviceUuid: 'new-uuid',
      name: 'New Phone',
      status: 'ACTIVE',
    });

    const first = await service.getTransferStatus('req-1');
    expect(first.status).toBe('APPROVED');
    expect((first as any).accessToken).toBeDefined();

    // Second call with the same requestId must NOT mint tokens again
    const second = await service.getTransferStatus('req-1');
    expect(second.status).toBe('COMPLETED');
    expect((second as any).accessToken).toBeUndefined();
  });

  it('prevents concurrent double-use of OTP in verifyOtp', async () => {
    prisma.otpCode.findFirst.mockResolvedValue({
      id: 'otp-1',
      identifier: 'alice@example.com',
      code: '123456',
      verified: false,
      expiresAt: new Date(Date.now() + 60_000),
    });
    prisma.otpCode.updateMany.mockResolvedValue({ count: 0 });

    await expect(
      service.verifyOtp({ identifier: 'alice@example.com', code: '123456' })
    ).rejects.toThrow(UnauthorizedException);
  });

  it('rejects verify2Fa when deviceUuid does not match tempToken or PIN is unset', async () => {
    jwtService.verify.mockReturnValue({
      sub: 'u-1',
      is2FaPending: true,
      deviceUuid: 'uuid-expected',
    });

    await expect(
      service.verify2Fa({
        tempToken: 'tok',
        pin: '123456',
        deviceUuid: 'uuid-other',
      } as any)
    ).rejects.toThrow(UnauthorizedException);

    prisma.user.findUnique.mockResolvedValue({
      id: 'u-1',
      status: 'ACTIVE',
      twoFactorPin: null,
    });
    await expect(
      service.verify2Fa({
        tempToken: 'tok',
        pin: '123456',
        deviceUuid: 'uuid-expected',
      } as any)
    ).rejects.toThrow(UnauthorizedException);
  });

  it('invalidates Redis auth cache when single-device policy displaces old devices', async () => {
    prisma.session.findMany.mockResolvedValue([{ deviceId: 'old-dev-1' }]);
    prisma.device.findMany.mockResolvedValue([
      { id: 'old-dev-1', pushToken: null, deviceUuid: 'uuid-old' },
    ]);

    await service.generateTokens('u-1', 'new-dev-2');

    expect(redisService.del).toHaveBeenCalledWith('auth:ok:u-1:old-dev-1');
  });
});
