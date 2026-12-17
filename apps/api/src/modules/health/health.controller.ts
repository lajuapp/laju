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

  @Get()
  async checkHealth(@Res() res: Response) {
    let dbStatus = 'down';
    let redisStatus = 'down';

    try {
      await Promise.race([
        this.prisma.$queryRaw`SELECT 1`,
        new Promise((_, reject) => setTimeout(() => reject(new Error('DB ping timeout')), 2000)),
      ]);
      dbStatus = 'up';
    } catch {
      dbStatus = 'down';
    }

    try {
      const pong = await Promise.race([
        this.redis.ping(),
        new Promise<string>((_, reject) => setTimeout(() => reject(new Error('Redis ping timeout')), 2000)),
      ]);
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
