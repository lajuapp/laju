import { OverloadProtectionGuard } from './overload-protection.middleware';

describe('OverloadProtectionGuard', () => {
  const createMockRes = () => {
    const headers: Record<string, string> = {};
    const res: any = {
      statusCode: 200,
      body: null,
      headers,
      setHeader: jest.fn((k: string, v: string) => {
        headers[k] = v;
      }),
      status: jest.fn((code: number) => {
        res.statusCode = code;
        return res;
      }),
      json: jest.fn((payload: any) => {
        res.body = payload;
        return res;
      }),
    };
    return res;
  };

  it('allows normal traffic when heap and event-loop lag are healthy', () => {
    const guard = new OverloadProtectionGuard({
      sampleMetrics: () => ({
        heapUsed: 200 * 1024 * 1024,
        heapLimit: 512 * 1024 * 1024,
        rss: 280 * 1024 * 1024,
        eventLoopLagMs: 12,
      }),
    });

    guard.evaluateSample(1000);
    const middleware = guard.middleware();
    const next = jest.fn();
    const res = createMockRes();

    middleware({ path: '/conversations', url: '/conversations' } as any, res, next);

    expect(next).toHaveBeenCalledTimes(1);
    expect(res.status).not.toHaveBeenCalled();
  });

  it('sheds non-critical HTTP traffic with 503 + Retry-After when heap > 85% while keeping /health open', () => {
    const guard = new OverloadProtectionGuard({
      maxHeapRatio: 0.85,
      sampleMetrics: () => ({
        heapUsed: 450 * 1024 * 1024, // ~87.9%
        heapLimit: 512 * 1024 * 1024,
        rss: 540 * 1024 * 1024,
        eventLoopLagMs: 40,
      }),
    });

    guard.evaluateSample(1000);
    const middleware = guard.middleware();

    // Non-critical request is shed with 503 + Retry-After
    const nextBlocked = jest.fn();
    const resBlocked = createMockRes();
    middleware({ path: '/conversations', url: '/conversations' } as any, resBlocked, nextBlocked);

    expect(nextBlocked).not.toHaveBeenCalled();
    expect(resBlocked.statusCode).toBe(503);
    expect(resBlocked.headers['Retry-After']).toBeDefined();
    expect(resBlocked.body?.error).toBe('SERVICE_OVERLOADED');

    // /health remains accessible
    const nextHealth = jest.fn();
    const resHealth = createMockRes();
    middleware({ path: '/health', url: '/health' } as any, resHealth, nextHealth);
    expect(nextHealth).toHaveBeenCalledTimes(1);
  });

  it('sheds traffic when event-loop lag exceeds 500ms', () => {
    const guard = new OverloadProtectionGuard({
      maxEventLoopLagMs: 500,
      sampleMetrics: () => ({
        heapUsed: 150 * 1024 * 1024,
        heapLimit: 512 * 1024 * 1024,
        rss: 200 * 1024 * 1024,
        eventLoopLagMs: 650,
      }),
    });

    guard.evaluateSample(1000);
    const middleware = guard.middleware();
    const next = jest.fn();
    const res = createMockRes();

    middleware({ path: '/users', url: '/users' } as any, res, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(503);
  });

  it('triggers self-watchdog fatal callback only after sustained critical load >= 30s and resets on recovery', () => {
    let heapUsed = 480 * 1024 * 1024; // ~93.75% (critical)
    const onFatalOverload = jest.fn();

    const guard = new OverloadProtectionGuard({
      criticalHeapRatio: 0.92,
      criticalDurationMs: 30_000,
      onFatalOverload,
      sampleMetrics: () => ({
        heapUsed,
        heapLimit: 512 * 1024 * 1024,
        rss: 580 * 1024 * 1024,
        eventLoopLagMs: 30,
      }),
    });

    // t=0: enters critical
    guard.evaluateSample(0);
    // t=20s: still below 30s threshold -> no restart
    guard.evaluateSample(20_000);
    expect(onFatalOverload).not.toHaveBeenCalled();

    // t=25s: recovers -> resets timer
    heapUsed = 300 * 1024 * 1024;
    guard.evaluateSample(25_000);
    expect(guard.getSnapshot().criticalSinceMs).toBeNull();

    // t=30s: enters critical again -> starts fresh 30s window
    heapUsed = 485 * 1024 * 1024;
    guard.evaluateSample(30_000);
    guard.evaluateSample(59_000);
    expect(onFatalOverload).not.toHaveBeenCalled();

    // t=60s: 30s sustained critical -> triggers fatal self-heal ONCE
    guard.evaluateSample(60_000);
    guard.evaluateSample(65_000);
    expect(onFatalOverload).toHaveBeenCalledTimes(1);
  });
});
