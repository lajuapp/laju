import {
  Injectable,
  CanActivate,
  ExecutionContext,
  UnauthorizedException,
  ForbiddenException,
  HttpException,
  HttpStatus,
} from '@nestjs/common';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';

export function hashApiKey(rawKey: string): string {
  return crypto
    .createHash('sha256')
    .update(`laju:gateway:apikey:v1:${rawKey.trim()}`)
    .digest('hex');
}

@Injectable()
export class ExternalAppGuard implements CanActivate {
  private readonly memoryBuckets = new Map<string, { count: number; resetAt: number }>();

  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService
  ) {}

  async canActivate(context: ExecutionContext): Promise<boolean> {
    const req = context.switchToHttp().getRequest();
    const authHeader: string = req.headers?.['authorization'] || '';
    const bearer = authHeader.startsWith('Bearer ') ? authHeader.slice(7).trim() : '';
    const rawKey = bearer || (req.headers?.['x-laju-api-key'] as string)?.trim() || '';

    if (!rawKey) {
      throw new UnauthorizedException('API Key LAJU Gateway diperlukan (Authorization: Bearer <key>)');
    }

    const keyHash = hashApiKey(rawKey);
    const cacheKey = `gw:app:${keyHash}`;
    let app: any = null;

    try {
      const cached = await this.redis.get(cacheKey);
      if (cached) {
        app = JSON.parse(cached);
      }
    } catch (_) {}

    if (!app) {
      app = await this.prisma.externalApp.findUnique({
        where: { apiKeyHash: keyHash },
      });
      if (app) {
        try {
          await this.redis.set(cacheKey, JSON.stringify(app), 'EX', 60);
        } catch (_) {}
      }
    }

    if (!app) {
      throw new UnauthorizedException('API Key LAJU Gateway tidak valid');
    }

    if (app.status !== 'ACTIVE') {
      throw new ForbiddenException(`Aplikasi mitra sedang berstatus ${app.status}`);
    }

    const forwarded = req.headers?.['x-forwarded-for'];
    const clientIp =
      (Array.isArray(forwarded) ? forwarded[0] : forwarded?.split(',')[0])?.trim() ||
      req.ip ||
      req.socket?.remoteAddress ||
      'unknown';

    if (Array.isArray(app.allowedIps) && app.allowedIps.length > 0) {
      const normalizedIp = clientIp.replace(/^::ffff:/, '');
      const allowed = app.allowedIps.some(
        (ip: string) => ip.trim() === normalizedIp || ip.trim() === clientIp
      );
      if (!allowed) {
        throw new ForbiddenException(`IP sumber (${normalizedIp}) tidak diizinkan untuk aplikasi ini`);
      }
    }

    // Per-app rate limit (requests per minute)
    const limit = Math.max(5, Number(app.rateLimitPerMin) || 60);
    const allowedByRate = await this.consumeRateLimit(`gw:rl:app:${app.id}`, limit, 60);
    if (!allowedByRate) {
      throw new HttpException(
        {
          statusCode: HttpStatus.TOO_MANY_REQUESTS,
          error: 'RATE_LIMIT_EXCEEDED',
          message: `Batas kuota permintaan (${limit}/menit) untuk aplikasi ini telah tercapai`,
        },
        HttpStatus.TOO_MANY_REQUESTS
      );
    }

    req.externalApp = app;
    req.clientIp = clientIp.replace(/^::ffff:/, '');
    return true;
  }

  private async consumeRateLimit(key: string, limit: number, windowSeconds: number): Promise<boolean> {
    try {
      const client = this.redis.getClient();
      if (client) {
        const count = await client.incr(key);
        if (count === 1) {
          await client.expire(key, windowSeconds);
        }
        return count <= limit;
      }
    } catch (_) {}

    // Bounded in-memory fallback when Redis is unreachable
    const now = Date.now();
    const bucket = this.memoryBuckets.get(key);
    if (!bucket || bucket.resetAt <= now) {
      if (this.memoryBuckets.size > 5000) {
        const oldest = this.memoryBuckets.keys().next().value;
        if (oldest) this.memoryBuckets.delete(oldest);
      }
      this.memoryBuckets.set(key, { count: 1, resetAt: now + windowSeconds * 1000 });
      return true;
    }
    bucket.count += 1;
    return bucket.count <= limit;
  }
}
