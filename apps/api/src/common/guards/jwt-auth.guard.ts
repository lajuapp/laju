import {
  Injectable,
  CanActivate,
  ExecutionContext,
  UnauthorizedException,
  ForbiddenException,
  Optional
} from '@nestjs/common';
import { JwtService } from '@nestjs/jwt';
import { ConfigService } from '@nestjs/config';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';

@Injectable()
export class JwtAuthGuard implements CanActivate {
  private static lastTouchMap = new Map<string, number>();
  private static readonly MAX_TOUCH_ENTRIES = 5_000;
  private static readonly AUTH_CACHE_TTL_SEC = 15;

  constructor(
    private readonly jwtService: JwtService,
    private readonly configService: ConfigService,
    private readonly prisma: PrismaService,
    @Optional() private readonly redis?: RedisService
  ) {}

  private static setTouchEntry(key: string, now: number) {
    if (JwtAuthGuard.lastTouchMap.size >= JwtAuthGuard.MAX_TOUCH_ENTRIES) {
      const oldestKey = JwtAuthGuard.lastTouchMap.keys().next().value;
      if (oldestKey) JwtAuthGuard.lastTouchMap.delete(oldestKey);
    }
    JwtAuthGuard.lastTouchMap.set(key, now);
  }

  async canActivate(context: ExecutionContext): Promise<boolean> {
    const request = context.switchToHttp().getRequest();
    const authHeader = request.headers['authorization'];
    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      throw new UnauthorizedException('Missing authorization token');
    }

    const token = authHeader.substring(7);
    try {
      const secret = this.configService.get<string>('JWT_SECRET');
      let payload: any;
      try {
        payload = this.jwtService.verify(token, { secret });
      } catch (verifyErr: any) {
        if (verifyErr?.name === 'TokenExpiredError') {
          const decoded = this.jwtService.verify(token, { secret, ignoreExpiration: true });
          if (decoded && !decoded.is2FaPending && decoded.sub && decoded.deviceId) {
            payload = decoded;
          } else {
            throw verifyErr;
          }
        } else {
          throw verifyErr;
        }
      }

      if (!payload?.sub || payload.is2FaPending) {
        throw new UnauthorizedException('Invalid or incomplete authentication token');
      }

      const authCacheKey = `auth:ok:${payload.sub}:${payload.deviceId || 'nodev'}`;
      let cachedOk = false;
      if (this.redis) {
        try {
          cachedOk = (await this.redis.get(authCacheKey)) === '1';
        } catch (_) {}
      }

      if (!cachedOk) {
        const now = new Date();
        // Run minimal-column user, device, and session checks in parallel (1 roundtrip instead of 3 serial).
        // Never fail-open on DB errors so revoked/suspended sessions can never be cached as valid.
        const [user, device, session] = await Promise.all([
          this.prisma.user.findUnique({
            where: { id: payload.sub },
            select: { id: true, status: true, suspendedReason: true },
          }),
          payload.deviceId
            ? this.prisma.device.findUnique({
                where: { id: payload.deviceId },
                select: { id: true, userId: true, status: true },
              })
            : Promise.resolve(null),
          payload.deviceId
            ? this.prisma.session.findFirst({
                where: {
                  userId: payload.sub,
                  deviceId: payload.deviceId,
                  expiresAt: { gt: now },
                },
                select: { id: true },
              })
            : Promise.resolve({ id: 'no-device' }),
        ]);

        if (!user) {
          throw new UnauthorizedException('User not found');
        }
        if (user.status === 'SUSPENDED') {
          throw new ForbiddenException({
            statusCode: 403,
            error: 'ACCOUNT_SUSPENDED',
            message: 'Akun Anda telah ditangguhkan.',
            reason: user.suspendedReason || 'Pelanggaran ketentuan layanan'
          });
        }
        if (user.status !== 'ACTIVE') {
          throw new UnauthorizedException('User is not active');
        }

        if (payload.deviceId) {
          if (
            device &&
            (device.userId !== payload.sub ||
              device.status === 'REVOKED' ||
              device.status === 'CONTAINED' ||
              device.status === 'DECOMMISSIONED' ||
              device.status === 'INACTIVE')
          ) {
            throw new UnauthorizedException('Device session has been displaced or inactivated');
          }
          if (!session) {
            throw new UnauthorizedException('Session has been terminated or displaced');
          }
        }

        if (this.redis) {
          this.redis.set(authCacheKey, '1', 'EX', JwtAuthGuard.AUTH_CACHE_TTL_SEC).catch(() => {});
        }
      }

      request.user = {
        userId: payload.sub,
        deviceId: payload.deviceId
      };

      // Throttled presence + lastSeenAt update (at most once every 20s per device/user)
      const now = Date.now();
      const touchKey = payload.deviceId || `user_${payload.sub}`;
      const lastTouch = JwtAuthGuard.lastTouchMap.get(touchKey) || 0;
      if (now - lastTouch > 20000) {
        JwtAuthGuard.setTouchEntry(touchKey, now);
        if (this.redis) {
          this.redis.set(`user:${payload.sub}:online`, '1', 'EX', 120).catch(() => {});
        }
        if (payload.deviceId) {
          this.prisma.device.update({
            where: { id: payload.deviceId },
            data: { lastSeenAt: new Date() }
          }).catch(() => {});
        } else {
          this.prisma.device.updateMany({
            where: { userId: payload.sub, status: 'ACTIVE' },
            data: { lastSeenAt: new Date() }
          }).catch(() => {});
        }
      }
      return true;
    } catch (err: any) {
      if (err instanceof ForbiddenException) {
        throw err;
      }
      throw new UnauthorizedException(err.message || 'Invalid token');
    }
  }
}
