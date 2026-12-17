import { Request, Response, NextFunction } from 'express';

interface RateBucket {
  count: number;
  resetAt: number;
}

const WINDOW_MS = 60_000;
const MAX_BUCKETS = 20_000;

/**
 * Lightweight, bounded-memory per-IP HTTP rate limiter to protect auth, upload,
 * and general API endpoints from flood/DoS/client retry-loop crashes.
 */
export function createRateLimitMiddleware() {
  const buckets = new Map<string, RateBucket>();

  // Periodically prune expired entries so the map never leaks memory
  const sweeper = setInterval(() => {
    const now = Date.now();
    for (const [key, bucket] of buckets.entries()) {
      if (bucket.resetAt <= now) {
        buckets.delete(key);
      }
    }
  }, WINDOW_MS);
  if (typeof (sweeper as any).unref === 'function') {
    (sweeper as any).unref();
  }

  return (req: Request, res: Response, next: NextFunction) => {
    const path = req.path || req.url || '';
    const method = (req.method || 'GET').toUpperCase();

    // Never throttle healthchecks or public media GET streaming
    if (
      path === '/health' ||
      (method === 'GET' &&
        (path.startsWith('/attachments/media/') ||
          path.startsWith('/attachments/avatar/') ||
          path.startsWith('/status/media/') ||
          path.startsWith('/admin/media/')))
    ) {
      return next();
    }

    let tier = 'general';
    let limit = 300; // 300 req/min per IP for normal traffic

    if (
      path.startsWith('/auth/send-otp') ||
      path.startsWith('/auth/verify-otp') ||
      path.startsWith('/auth/verify-2fa') ||
      path.startsWith('/auth/login') ||
      path.startsWith('/auth/register') ||
      path.startsWith('/admin/auth/login') ||
      path.startsWith('/identity/register') ||
      path.startsWith('/identity/restore') ||
      path.startsWith('/identity/transfer-status/') ||
      path.startsWith('/migration/') ||
      path.startsWith('/devices/challenge') ||
      path.startsWith('/devices/verify')
    ) {
      tier = 'auth';
      limit = 30;
    } else if (path.startsWith('/v1/gateway/')) {
      // External OTP Gateway enforces per-app & per-(app, user) Redis rate limits in ExternalAppGuard/GatewayService;
      // keep a high IP safety cap so high-volume partner NAT servers aren't prematurely capped at 300/min.
      tier = 'gateway';
      limit = 2000;
    } else if (
      method === 'POST' &&
      (path.startsWith('/attachments/media') ||
        path.startsWith('/attachments/avatar') ||
        path.startsWith('/status/upload'))
    ) {
      tier = 'upload';
      limit = 45;
    }

    const forwarded = req.headers['x-forwarded-for'];
    const ip =
      (Array.isArray(forwarded) ? forwarded[0] : forwarded?.split(',')[0])?.trim() ||
      req.ip ||
      req.socket?.remoteAddress ||
      'unknown';

    const key = `${tier}:${ip}`;
    const now = Date.now();
    let bucket = buckets.get(key);

    if (!bucket || bucket.resetAt <= now) {
      if (buckets.size >= MAX_BUCKETS) {
        const oldestKey = buckets.keys().next().value;
        if (oldestKey) buckets.delete(oldestKey);
      }
      bucket = { count: 1, resetAt: now + WINDOW_MS };
      buckets.set(key, bucket);
      return next();
    }

    bucket.count += 1;
    if (bucket.count > limit) {
      const retryAfterSec = Math.max(1, Math.ceil((bucket.resetAt - now) / 1000));
      res.setHeader('Retry-After', String(retryAfterSec));
      return res.status(429).json({
        statusCode: 429,
        message: 'Terlalu banyak permintaan, silakan coba beberapa saat lagi',
        retryAfterSeconds: retryAfterSec,
      });
    }

    return next();
  };
}
