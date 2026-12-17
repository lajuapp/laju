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
    let dbLatencyMs = 0;
    let redisStatus = 'down';
    let redisLatencyMs = 0;

    const dbStart = Date.now();
    try {
      await this.withTimeout(this.prisma.$queryRaw`SELECT 1`, 2000, 'DB ping timeout');
      dbStatus = 'up';
      dbLatencyMs = Date.now() - dbStart;
    } catch {
      dbStatus = 'down';
      dbLatencyMs = Date.now() - dbStart;
    }

    const redisStart = Date.now();
    try {
      const pong = await this.withTimeout(this.redis.ping(), 2000, 'Redis ping timeout');
      if (pong === 'PONG') {
        redisStatus = 'up';
      }
      redisLatencyMs = Date.now() - redisStart;
    } catch {
      redisStatus = 'down';
      redisLatencyMs = Date.now() - redisStart;
    }

    let openIncidents: Array<{
      id: string;
      title: string;
      description: string;
      severity: string;
      status: string;
      createdAt: Date;
    }> = [];
    if (dbStatus === 'up') {
      try {
        openIncidents = await this.withTimeout(
          this.prisma.incident.findMany({
            where: { status: { in: ['OPEN', 'CONTAINED'] } },
            orderBy: { createdAt: 'desc' },
            take: 10,
            select: {
              id: true,
              title: true,
              description: true,
              severity: true,
              status: true,
              createdAt: true,
            },
          }),
          1500,
          'Incident fetch timeout'
        );
      } catch {
        openIncidents = [];
      }
    }

    const resources = getActiveOverloadMetrics();
    const healthy = dbStatus === 'up' && redisStatus === 'up' && !(resources?.critical);
    const httpStatus = dbStatus === 'up' && !(resources?.critical)
      ? HttpStatus.OK
      : HttpStatus.SERVICE_UNAVAILABLE;

    return res.status(httpStatus).json({
      status: healthy ? 'ok' : (resources?.overloaded ? 'overloaded' : 'degraded'),
      timestamp: new Date().toISOString(),
      uptimeSeconds: Math.floor(process.uptime()),
      services: {
        database: dbStatus,
        redis: redisStatus,
      },
      latenciesMs: {
        database: dbLatencyMs,
        redis: redisLatencyMs,
      },
      incidents: openIncidents,
      ...(resources ? { resources } : {})
    });
  }
}
