import { Controller, Get, Res, HttpStatus } from '@nestjs/common';
import { Response } from 'express';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { getActiveOverloadMetrics } from '../../common/middleware/overload-protection.middleware';

@Controller('health')
export class HealthController {
  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService
  ) {}

  private async withTimeout<T>(promise: Promise<T>, ms: number, label: string): Promise<T> {
    let timer: NodeJS.Timeout | undefined;
    try {
      return await Promise.race([
        promise,
        new Promise<T>((_, reject) => {
          timer = setTimeout(() => reject(new Error(label)), ms);
          if (typeof (timer as any).unref === 'function') {
            (timer as any).unref();
          }
        }),
      ]);
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  @Get()
  async checkHealth(@Res() res: Response) {
    let dbStatus = 'down';
    let redisStatus = 'down';

    try {
      await this.withTimeout(this.prisma.$queryRaw`SELECT 1`, 2000, 'DB ping timeout');
      dbStatus = 'up';
    } catch {
      dbStatus = 'down';
    }

    try {
      const pong = await this.withTimeout(this.redis.ping(), 2000, 'Redis ping timeout');
      if (pong === 'PONG') {
        redisStatus = 'up';
      }
    } catch {
      redisStatus = 'down';
    }

    const resources = getActiveOverloadMetrics();
    const healthy = dbStatus === 'up' && redisStatus === 'up' && !(resources?.critical);
    const httpStatus = dbStatus === 'up' && !(resources?.critical)
      ? HttpStatus.OK
      : HttpStatus.SERVICE_UNAVAILABLE;

    return res.status(httpStatus).json({
      status: healthy ? 'ok' : (resources?.overloaded ? 'overloaded' : 'degraded'),
      timestamp: new Date().toISOString(),
      services: {
        database: dbStatus,
        redis: redisStatus
      },
      ...(resources ? { resources } : {})
    });
  }
}
