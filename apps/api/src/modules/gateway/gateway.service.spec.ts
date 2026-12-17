import { BadRequestException, ForbiddenException, HttpException } from '@nestjs/common';
import { GatewayService } from './gateway.service';
import { WebhookDispatcherService } from './webhook-dispatcher.service';

describe('GatewayService & WebhookDispatcherService', () => {
  const mockApp = {
    id: 'app-1',
    name: 'TokoABC',
    slug: 'tokoabc',
    domain: 'app.tokoabc.com',
    logoUrl: null,
    allowUsernameTarget: true,
    rateLimitPerMin: 60,
    maxOtpPerUser5Min: 3,
    status: 'ACTIVE',
    webhookUrl: 'https://example.com/webhook',
    webhookSecret: 'whsec_test_secret_123',
  };

  function createHarness(options?: { blocked?: boolean }) {
    const published: Array<{ channel: string; payload: any }> = [];
    const webhookEvents: Array<{ event: string; data: any }> = [];
    const audits = new Map<string, any>();

    const prismaMock: any = {
      user: {
        findFirst: jest.fn(async ({ where }: any) => {
          if (where?.username?.equals?.toLowerCase() === 'budi') {
            return { id: 'user-1', username: 'budi', status: 'ACTIVE' };
          }
          return null;
        }),
      },
      externalApp: {
        findUnique: jest.fn(async ({ where }: any) => (where.id === 'app-1' ? mockApp : null)),
      },
      externalAppLink: {
        findUnique: jest.fn(async () =>
          options?.blocked
            ? { id: 'lnk-1', appId: 'app-1', userId: 'user-1', linkToken: 'laju_lnk_1', status: 'BLOCKED' }
            : null
        ),
        upsert: jest.fn(async ({ create }: any) => ({ id: 'lnk-1', ...create })),
        update: jest.fn(async () => ({})),
      },
      externalOtpAudit: {
        create: jest.fn(async ({ data }: any) => {
          audits.set(data.requestId, { id: 'aud-1', ...data });
          return audits.get(data.requestId);
        }),
        updateMany: jest.fn(async ({ where, data }: any) => {
          const item = audits.get(where.requestId);
          if (item) Object.assign(item, data);
          return { count: item ? 1 : 0 };
        }),
      },
      device: {
        findMany: jest.fn(async () => []),
      },
    };

    const redisMock: any = {
      getClient: jest.fn(() => null), // exercises deterministic in-memory fallback
      publish: jest.fn(async (channel: string, msg: string) => {
        published.push({ channel, payload: JSON.parse(msg) });
      }),
    };

    const webhookDispatcher = new WebhookDispatcherService();
    jest.spyOn(webhookDispatcher, 'dispatch').mockImplementation((_app, event, data) => {
      webhookEvents.push({ event, data });
    });

    const service = new GatewayService(prismaMock, redisMock, webhookDispatcher);
    return { service, webhookDispatcher, published, webhookEvents, audits };
  }

  it('signs webhook payloads deterministically with HMAC-SHA256', () => {
    const dispatcher = new WebhookDispatcherService();
    const sig1 = dispatcher.signPayload('whsec_abc', 1700000000, '{"ok":true}');
    const sig2 = dispatcher.signPayload('whsec_abc', 1700000000, '{"ok":true}');
    expect(sig1).toMatch(/^t=1700000000,v1=[0-9a-f]{64}$/);
    expect(sig1).toBe(sig2);
  });

  it('sends OTP, verifies once, notifies user, and blocks replay', async () => {
    const { service, published, webhookEvents } = createHarness();

    const sent = await service.sendOtp(mockApp, {
      recipient: '@budi',
      purpose: 'LOGIN',
      codeMode: 'LAJU_GENERATED',
      codeLength: 6,
      ttlSeconds: 300,
    });

    expect(sent.requestId).toMatch(/^otp_/);
    const otpEvent = published.find((p) => p.payload.type === 'LAJU_VERIFY_OTP');
    expect(otpEvent).toBeDefined();
    const code = otpEvent!.payload.code;
    expect(code).toMatch(/^\d{6}$/);

    // Verify succeeds once
    const verified = await service.verifyOtp(mockApp, {
      requestId: sent.requestId,
      code,
    });
    expect(verified.verified).toBe(true);
    expect(webhookEvents.some((w) => w.event === 'otp.verified')).toBe(true);

    // Replay MUST fail
    await expect(
      service.verifyOtp(mockApp, { requestId: sent.requestId, code })
    ).rejects.toThrow(BadRequestException);
  });

  it('locks out OTP after 5 wrong verification attempts', async () => {
    const { service } = createHarness();
    const sent = await service.sendOtp(mockApp, {
      recipient: '@budi',
      codeMode: 'PARTNER_PROVIDED',
      code: '123456',
    });

    for (let i = 0; i < 5; i++) {
      await expect(
        service.verifyOtp(mockApp, { requestId: sent.requestId, code: '000000' })
      ).rejects.toThrow(BadRequestException);
    }

    // Even the real code is now rejected because token was purged after 5 failures
    await expect(
      service.verifyOtp(mockApp, { requestId: sent.requestId, code: '123456' })
    ).rejects.toThrow(BadRequestException);
  });

  it('enforces per-user 5-minute anti-bombing rate limit and user app blocks', async () => {
    const { service } = createHarness();
    for (let i = 0; i < 3; i++) {
      await service.sendOtp(mockApp, { recipient: '@budi' });
    }
    await expect(service.sendOtp(mockApp, { recipient: '@budi' })).rejects.toThrow(HttpException);

    const blockedHarness = createHarness({ blocked: true });
    await expect(
      blockedHarness.service.sendOtp(mockApp, { recipient: '@budi' })
    ).rejects.toThrow(ForbiddenException);
  });

  it('supports QR anonymous pairing and number-matching push approval', async () => {
    const { service, webhookEvents } = createHarness();

    const session = await service.createConnectSession(mockApp, { state: 'xyz' });
    expect(session.deepLink).toBe(`laju://connect/${session.sessionToken}`);

    const confirmed = await service.confirmConnectSession('user-1', session.sessionToken);
    expect(confirmed.success).toBe(true);
    expect(webhookEvents.some((w) => w.event === 'app.connected')).toBe(true);

    const challenge = await service.sendAuthChallenge(mockApp, {
      recipient: '@budi',
      purpose: 'LOGIN',
      ip: '103.1.2.3',
      device: 'Chrome on macOS',
    });
    expect(challenge.numberMatch).toMatch(/^\d{2}$/);

    // Wrong number rejected
    const wrongNum = challenge.numberMatch === '99' ? '10' : '99';
    await expect(
      service.respondToAuthChallenge('user-1', challenge.requestId, {
        action: 'APPROVE',
        selectedNumber: wrongNum,
      })
    ).rejects.toThrow(BadRequestException);

    // Matching number approved
    const approved = await service.respondToAuthChallenge('user-1', challenge.requestId, {
      action: 'APPROVE',
      selectedNumber: challenge.numberMatch,
    });
    expect(approved.status).toBe('APPROVED');
    expect(webhookEvents.some((w) => w.event === 'auth.approved')).toBe(true);
  });

  it('blocks SSRF private/loopback/metadata webhook targets', async () => {
    const dispatcher = new WebhookDispatcherService();
    expect((await dispatcher.assertSafeWebhookUrl('http://127.0.0.1:6379')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('http://localhost:3000/admin')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('http://169.254.169.254/latest/meta-data/')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('http://10.0.0.5/hook')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('http://192.168.1.10/hook')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('http://172.17.0.1/hook')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('http://[::1]/hook')).safe).toBe(false);
    expect((await dispatcher.assertSafeWebhookUrl('ftp://example.com/hook')).safe).toBe(false);
  });

  it('prevents concurrent double-verify race condition and scrubs OTP code from inbox', async () => {
    const { service, published } = createHarness();
    const sent = await service.sendOtp(mockApp, {
      recipient: '@budi',
      codeMode: 'LAJU_GENERATED',
      codeLength: 6,
    });
    const code = published.find((p) => p.payload.type === 'LAJU_VERIFY_OTP')!.payload.code;

    // Fire 2 concurrent verifyOtp calls with the exact same valid OTP
    const results = await Promise.allSettled([
      service.verifyOtp(mockApp, { requestId: sent.requestId, code }),
      service.verifyOtp(mockApp, { requestId: sent.requestId, code }),
    ]);

    const fulfilled = results.filter((r) => r.status === 'fulfilled');
    const rejected = results.filter((r) => r.status === 'rejected');
    expect(fulfilled.length).toBe(1);
    expect(rejected.length).toBe(1);

    // Verify plaintext OTP code was scrubbed from inbox after verification
    const inbox = await service.getVerifyInbox('user-1');
    const item = inbox.find((i) => i.requestId === sent.requestId);
    expect(item?.status).toBe('VERIFIED');
    expect(item?.code).toBeNull();
  });
});
