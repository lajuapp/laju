import { ExecutionContext, UnauthorizedException, ForbiddenException } from '@nestjs/common';
import { JwtAuthGuard } from './jwt-auth.guard';

describe('JwtAuthGuard security hardening', () => {
  let guard: JwtAuthGuard;
  let jwtService: any;
  let configService: any;
  let prisma: any;
  let redis: any;

  const makeCtx = (token = 'Bearer test.jwt.token'): ExecutionContext =>
    ({
      switchToHttp: () => ({
        getRequest: () => ({
          headers: { authorization: token },
        }),
      }),
    }) as any;

  beforeEach(() => {
    jwtService = { verify: jest.fn() };
    configService = { get: jest.fn().mockReturnValue('secret') };
    prisma = {
      user: { findUnique: jest.fn() },
      device: {
        findUnique: jest.fn(),
        update: jest.fn().mockResolvedValue({}),
        updateMany: jest.fn().mockResolvedValue({}),
      },
      session: { findFirst: jest.fn() },
    };
    redis = {
      get: jest.fn().mockResolvedValue(null),
      set: jest.fn().mockResolvedValue('OK'),
    };
    guard = new JwtAuthGuard(jwtService, configService, prisma, redis);
  });

  it('rejects unexpired 2FA tempToken (is2FaPending: true) so 2FA cannot be bypassed', async () => {
    jwtService.verify.mockReturnValue({
      sub: 'user-1',
      is2FaPending: true,
      deviceUuid: 'uuid-1',
    });

    await expect(guard.canActivate(makeCtx())).rejects.toThrow(UnauthorizedException);
    expect(prisma.user.findUnique).not.toHaveBeenCalled();
  });

  it('fails closed on DB error during session lookup and does not cache auth:ok', async () => {
    jwtService.verify.mockReturnValue({
      sub: 'user-1',
      deviceId: 'dev-1',
    });
    prisma.user.findUnique.mockResolvedValue({ id: 'user-1', status: 'ACTIVE' });
    prisma.device.findUnique.mockResolvedValue({ id: 'dev-1', userId: 'user-1', status: 'ACTIVE' });
    prisma.session.findFirst.mockRejectedValue(new Error('DB connection lost'));

    await expect(guard.canActivate(makeCtx())).rejects.toThrow(UnauthorizedException);
    expect(redis.set).not.toHaveBeenCalled();
  });

  it('rejects suspended users with ForbiddenException', async () => {
    jwtService.verify.mockReturnValue({
      sub: 'user-susp',
      deviceId: 'dev-1',
    });
    prisma.user.findUnique.mockResolvedValue({
      id: 'user-susp',
      status: 'SUSPENDED',
      suspendedReason: 'Policy violation',
    });
    prisma.device.findUnique.mockResolvedValue({ id: 'dev-1', userId: 'user-susp', status: 'ACTIVE' });
    prisma.session.findFirst.mockResolvedValue({ id: 'sess-1' });

    await expect(guard.canActivate(makeCtx())).rejects.toThrow(ForbiddenException);
  });

  it('rejects device belonging to a different user', async () => {
    jwtService.verify.mockReturnValue({
      sub: 'user-1',
      deviceId: 'dev-other',
    });
    prisma.user.findUnique.mockResolvedValue({ id: 'user-1', status: 'ACTIVE' });
    prisma.device.findUnique.mockResolvedValue({ id: 'dev-other', userId: 'user-2', status: 'ACTIVE' });
    prisma.session.findFirst.mockResolvedValue({ id: 'sess-1' });

    await expect(guard.canActivate(makeCtx())).rejects.toThrow(UnauthorizedException);
  });
});
