import {
  Injectable,
  BadRequestException,
  NotFoundException,
  ForbiddenException,
  HttpException,
  HttpStatus,
  Optional,
  Logger,
} from '@nestjs/common';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { GotifyService } from '../../infrastructure/gotify/gotify.service';
import { hashApiKey } from './external-app.guard';
import { WebhookDispatcherService } from './webhook-dispatcher.service';
import {
  SendExternalOtpDto,
  VerifyExternalOtpDto,
  CreateConnectSessionDto,
  SendAuthChallengeDto,
  RespondAuthChallengeDto,
  CreateExternalAppDto,
  UpdateExternalAppDto,
} from './dto/gateway.dto';

interface CachedOtpRecord {
  requestId: string;
  appId: string;
  appName: string;
  appDomain?: string | null;
  appLogoUrl?: string | null;
  userId: string;
  purpose: string;
  codeMode: 'LAJU_GENERATED' | 'PARTNER_PROVIDED';
  codeHash: string;
  attempts: number;
  maxAttempts: number;
  status: string;
  expiresAt: number;
}

interface CachedChallengeRecord {
  requestId: string;
  appId: string;
  appName: string;
  appDomain?: string | null;
  appLogoUrl?: string | null;
  userId: string;
  purpose: string;
  numberMatch: string;
  numberOptions: string[];
  ip?: string | null;
  location?: string | null;
  device?: string | null;
  status: 'QUEUED' | 'DELIVERED' | 'APPROVED' | 'REJECTED';
  expiresAt: number;
}

interface CachedConnectSession {
  sessionToken: string;
  appId: string;
  appName: string;
  appDomain?: string | null;
  appLogoUrl?: string | null;
  state?: string | null;
  status: 'PENDING' | 'CONNECTED';
  linkToken?: string;
  userId?: string;
  expiresAt: number;
}

@Injectable()
export class GatewayService {
  private readonly logger = new Logger(GatewayService.name);
  private readonly memStore = new Map<string, { value: string; expiresAt: number }>();
  private readonly memPairRates = new Map<string, { count: number; resetAt: number }>();

  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService,
    private readonly webhookDispatcher: WebhookDispatcherService,
    @Optional() private readonly gotify?: GotifyService
  ) {}

  // ─── Ephemeral Store Helpers (Redis primary, bounded memory fallback) ───

  private async setEphemeral(key: string, value: any, ttlSeconds: number): Promise<void> {
    const serialized = JSON.stringify(value);
    try {
      const client = this.redis.getClient();
      if (client) {
        await this.redis.set(key, serialized, 'EX', ttlSeconds);
        return;
      }
    } catch (_) {}

    if (this.memStore.size > 10_000) {
      const oldest = this.memStore.keys().next().value;
      if (oldest) this.memStore.delete(oldest);
    }
    this.memStore.set(key, { value: serialized, expiresAt: Date.now() + ttlSeconds * 1000 });
  }

  private async getEphemeral<T>(key: string): Promise<T | null> {
    try {
      const client = this.redis.getClient();
      if (client) {
        const raw = await this.redis.get(key);
        return raw ? (JSON.parse(raw) as T) : null;
      }
    } catch (_) {}

    const item = this.memStore.get(key);
    if (!item) return null;
    if (item.expiresAt <= Date.now()) {
      this.memStore.delete(key);
      return null;
    }
    return JSON.parse(item.value) as T;
  }

  /**
   * Atomically deletes a key and returns true ONLY for the single caller that actually deleted it.
   * Prevents concurrent TOCTOU double-verify / double-approve race conditions.
   */
  private async delEphemeralAtomic(key: string): Promise<boolean> {
    try {
      const client = this.redis.getClient();
      if (client) {
        const removed = await client.del(key);
        this.memStore.delete(key);
        return removed === 1;
      }
    } catch (_) {}
    return this.memStore.delete(key);
  }

  private async delEphemeral(key: string): Promise<void> {
    await this.delEphemeralAtomic(key);
  }

  private async consumePairRateLimit(
    appId: string,
    userId: string,
    maxPer5Min: number
  ): Promise<boolean> {
    const key = `gw:rl:pair:${appId}:${userId}`;
    const windowSec = 300;
    try {
      const client = this.redis.getClient();
      if (client) {
        const count = await client.incr(key);
        if (count === 1) {
          await client.expire(key, windowSec);
        }
        return count <= maxPer5Min;
      }
    } catch (_) {}

    const now = Date.now();
    const bucket = this.memPairRates.get(key);
    if (!bucket || bucket.resetAt <= now) {
      if (this.memPairRates.size > 10_000) {
        const oldest = this.memPairRates.keys().next().value;
        if (oldest) this.memPairRates.delete(oldest);
      }
      this.memPairRates.set(key, { count: 1, resetAt: now + windowSec * 1000 });
      return true;
    }
    bucket.count += 1;
    return bucket.count <= maxPer5Min;
  }

  private hashOtp(requestId: string, code: string): string {
    return crypto
      .createHash('sha256')
      .update(`laju:otp:v1:${requestId}:${code.trim()}`)
      .digest('hex');
  }

  private safeHashEqual(hexA: string, hexB: string): boolean {
    const bufA = Buffer.from(hexA, 'utf8');
    const bufB = Buffer.from(hexB, 'utf8');
    if (bufA.length !== bufB.length) return false;
    return crypto.timingSafeEqual(bufA, bufB);
  }

  private generateNumericCode(length: number): string {
    let out = '';
    for (let i = 0; i < length; i++) {
      out += String(crypto.randomInt(0, 10));
    }
    return out;
  }

  private generateNumberMatchOptions(): { match: string; options: string[] } {
    const picked = new Set<string>();
    while (picked.size < 3) {
      picked.add(String(crypto.randomInt(10, 100)));
    }
    const arr = Array.from(picked);
    const match = arr[0];
    // Shuffle 3 options
    for (let i = arr.length - 1; i > 0; i--) {
      const j = crypto.randomInt(0, i + 1);
      [arr[i], arr[j]] = [arr[j], arr[i]];
    }
    return { match, options: arr };
  }

  private async pushInboxItem(userId: string, item: Record<string, any>): Promise<void> {
    const key = `gw:inbox:${userId}`;
    const existing = (await this.getEphemeral<Array<Record<string, any>>>(key)) || [];
    const now = Date.now();
    const fresh = existing.filter((x) => typeof x.expiresAtMs === 'number' && x.expiresAtMs > now);
    fresh.unshift(item);
    const capped = fresh.slice(0, 20);
    await this.setEphemeral(key, capped, 600);
  }

  private async updateInboxItemStatus(
    userId: string,
    requestId: string,
    status: string,
    scrubSecret = false
  ): Promise<void> {
    const key = `gw:inbox:${userId}`;
    const existing = await this.getEphemeral<Array<Record<string, any>>>(key);
    if (!existing) return;
    const updated = existing.map((x) => {
      if (x.requestId !== requestId) return x;
      return scrubSecret ? { ...x, status, code: null } : { ...x, status };
    });
    await this.setEphemeral(key, updated, 600);
  }

  private async notifyUserRealtimeAndPush(
    userId: string,
    eventPayload: Record<string, any>,
    pushTitle: string,
    pushMessage: string
  ): Promise<void> {
    try {
      await this.redis.publish(`user:${userId}`, JSON.stringify(eventPayload));
    } catch (err: any) {
      this.logger.warn(`Failed to publish gateway event to user:${userId}: ${err?.message}`);
    }

    if (this.gotify) {
      try {
        const devices = await this.prisma.device.findMany({
          where: { userId, status: 'ACTIVE' },
          select: {
            pushToken: true,
            pushDevices: { select: { clientToken: true } },
          },
        });
        const tokens = new Set<string>();
        for (const d of devices) {
          if (d.pushToken) tokens.add(d.pushToken);
          for (const pd of d.pushDevices || []) {
            if (pd.clientToken) tokens.add(pd.clientToken);
          }
        }
        for (const token of tokens) {
          this.gotify
            .sendPushNotification({
              title: pushTitle,
              message: pushMessage,
              priority: 8,
              targetToken: token,
            })
            .catch(() => {});
        }
      } catch (_) {}
    }
  }

  private async resolveRecipientUser(
    app: any,
    recipientRaw: string,
    recipientType?: 'USERNAME' | 'LINK_TOKEN'
  ): Promise<{ user: { id: string; username: string; status: string }; link?: any }> {
    const recipient = (recipientRaw || '').trim();
    if (!recipient) {
      throw new BadRequestException('Target penerima wajib diisi');
    }

    const effectiveType =
      recipientType || (recipient.startsWith('laju_lnk_') ? 'LINK_TOKEN' : 'USERNAME');

    if (effectiveType === 'LINK_TOKEN') {
      const link = await this.prisma.externalAppLink.findUnique({
        where: { linkToken: recipient },
        include: { user: { select: { id: true, username: true, status: true } } },
      });
      if (!link || link.appId !== app.id) {
        throw new NotFoundException('Link token tidak ditemukan untuk aplikasi ini');
      }
      if (link.status === 'BLOCKED') {
        throw new ForbiddenException({
          statusCode: 403,
          error: 'USER_BLOCKED_APP',
          message: 'Pengguna telah memblokir permintaan verifikasi dari aplikasi ini',
        });
      }
      if (link.status !== 'ACTIVE') {
        throw new ForbiddenException('Koneksi aplikasi telah dicabut oleh pengguna');
      }
      if (link.user.status !== 'ACTIVE') {
        throw new ForbiddenException('Akun pengguna tidak aktif');
      }
      return { user: link.user, link };
    }

    // USERNAME target
    if (!app.allowUsernameTarget) {
      throw new ForbiddenException(
        'Aplikasi ini wajib menggunakan Link Token hasil pairing QR (pengiriman via @username dinonaktifkan)'
      );
    }

    const cleanUsername = recipient.replace(/^@+/, '');
    if (!cleanUsername) {
      throw new BadRequestException('Username penerima tidak valid');
    }

    const user = await this.prisma.user.findFirst({
      where: {
        username: { equals: cleanUsername, mode: 'insensitive' },
      },
      select: { id: true, username: true, status: true },
    });

    if (!user || user.status !== 'ACTIVE') {
      throw new NotFoundException('Akun LAJU penerima tidak ditemukan atau tidak aktif');
    }

    // Check if user explicitly blocked this app
    const existingLink = await this.prisma.externalAppLink.findUnique({
      where: { appId_userId: { appId: app.id, userId: user.id } },
    });
    if (existingLink?.status === 'BLOCKED') {
      throw new ForbiddenException({
        statusCode: 403,
        error: 'USER_BLOCKED_APP',
        message: 'Pengguna telah memblokir permintaan verifikasi dari aplikasi ini',
      });
    }

    return { user, link: existingLink };
  }

  // ═══════════════════════════════════════════════════════════════════════
  // 1. EXTERNAL PARTNER GATEWAY API (/v1/gateway/...)
  // ═══════════════════════════════════════════════════════════════════════

  async sendOtp(app: any, dto: SendExternalOtpDto, clientIp?: string) {
    const { user, link } = await this.resolveRecipientUser(
      app,
      dto.recipient,
      dto.recipientType
    );

    const maxPer5Min = Math.max(1, Number(app.maxOtpPerUser5Min) || 3);
    const allowed = await this.consumePairRateLimit(app.id, user.id, maxPer5Min);
    if (!allowed) {
      throw new HttpException(
        {
          statusCode: HttpStatus.TOO_MANY_REQUESTS,
          error: 'OTP_USER_RATE_LIMIT',
          message: `Batas pengiriman OTP untuk pengguna ini (${maxPer5Min}x per 5 menit) telah tercapai`,
        },
        HttpStatus.TOO_MANY_REQUESTS
      );
    }

    const codeMode = dto.codeMode || (dto.code ? 'PARTNER_PROVIDED' : 'LAJU_GENERATED');
    const codeLength = Math.min(8, Math.max(4, dto.codeLength ?? 6));
    let otpCode: string;

    if (codeMode === 'PARTNER_PROVIDED') {
      if (!dto.code || !/^\d{4,8}$/.test(dto.code.trim())) {
        throw new BadRequestException(
          'Mode PARTNER_PROVIDED wajib menyertakan field code berupa 4-8 digit angka'
        );
      }
      otpCode = dto.code.trim();
    } else {
      otpCode = this.generateNumericCode(codeLength);
    }

    const ttlSeconds = Math.min(600, Math.max(60, dto.ttlSeconds ?? 300));
    const now = new Date();
    const expiresAt = new Date(now.getTime() + ttlSeconds * 1000);
    const requestId = `otp_${crypto.randomBytes(12).toString('hex')}`;
    const purpose = dto.purpose || 'LOGIN';

    const record: CachedOtpRecord = {
      requestId,
      appId: app.id,
      appName: app.name,
      appDomain: app.domain,
      appLogoUrl: app.logoUrl,
      userId: user.id,
      purpose,
      codeMode,
      codeHash: this.hashOtp(requestId, otpCode),
      attempts: 0,
      maxAttempts: 5,
      status: 'QUEUED',
      expiresAt: expiresAt.getTime(),
    };

    await this.setEphemeral(`gw:otp:${requestId}`, record, ttlSeconds);

    await this.prisma.externalOtpAudit.create({
      data: {
        requestId,
        appId: app.id,
        userId: user.id,
        mode: 'OTP_CODE',
        purpose,
        status: 'QUEUED',
        clientIp: clientIp || null,
        expiresAt,
      },
    });

    if (link?.id) {
      this.prisma.externalAppLink
        .update({ where: { id: link.id }, data: { lastUsedAt: now } })
        .catch(() => {});
    }

    const eventPayload = {
      type: 'LAJU_VERIFY_OTP',
      requestId,
      appId: app.id,
      appName: app.name,
      appDomain: app.domain || null,
      appLogoUrl: app.logoUrl || null,
      purpose,
      code: otpCode,
      status: 'QUEUED',
      expiresAt: expiresAt.toISOString(),
      expiresAtMs: expiresAt.getTime(),
      createdAt: now.toISOString(),
      metadata: dto.metadata || null,
    };

    await this.pushInboxItem(user.id, eventPayload);

    await this.notifyUserRealtimeAndPush(
      user.id,
      eventPayload,
      `Kode Verifikasi — ${app.name}`,
      `Buka LAJU Verify untuk melihat kode verifikasi ${purpose} Anda.`
    );

    return {
      requestId,
      status: 'QUEUED',
      purpose,
      codeMode,
      expiresAt: expiresAt.toISOString(),
      ttlSeconds,
    };
  }

  async verifyOtp(app: any, dto: VerifyExternalOtpDto) {
    const key = `gw:otp:${dto.requestId}`;
    const record = await this.getEphemeral<CachedOtpRecord>(key);

    if (!record || record.appId !== app.id) {
      throw new BadRequestException('Kode OTP tidak valid, sudah digunakan, atau telah kedaluwarsa');
    }

    if (Date.now() > record.expiresAt) {
      await this.delEphemeral(key);
      await this.prisma.externalOtpAudit
        .updateMany({
          where: { requestId: dto.requestId, status: { in: ['QUEUED', 'DELIVERED'] } },
          data: { status: 'EXPIRED' },
        })
        .catch(() => {});
      throw new BadRequestException('Kode OTP telah kedaluwarsa');
    }

    const candidateHash = this.hashOtp(dto.requestId, dto.code);
    const isMatch = this.safeHashEqual(record.codeHash, candidateHash);

    if (!isMatch) {
      record.attempts += 1;
      const remaining = Math.max(0, record.maxAttempts - record.attempts);
      if (remaining === 0) {
        await this.delEphemeral(key);
        await this.updateInboxItemStatus(record.userId, dto.requestId, 'REJECTED', true);
        await this.prisma.externalOtpAudit
          .updateMany({
            where: { requestId: dto.requestId },
            data: { status: 'REJECTED', completedAt: new Date() },
          })
          .catch(() => {});
        throw new BadRequestException(
          'Kode OTP salah terlalu banyak (5x). Silakan minta kode baru.'
        );
      }

      const remainingTtl = Math.max(5, Math.ceil((record.expiresAt - Date.now()) / 1000));
      await this.setEphemeral(key, record, remainingTtl);
      throw new BadRequestException(
        `Kode OTP tidak cocok. Sisa percobaan: ${remaining}`
      );
    }

    // Consume atomically — only ONE concurrent request can win deletion
    const claimed = await this.delEphemeralAtomic(key);
    if (!claimed) {
      throw new BadRequestException('Kode OTP tidak valid, sudah digunakan, atau telah kedaluwarsa');
    }

    const now = new Date();
    await this.prisma.externalOtpAudit.updateMany({
      where: { requestId: dto.requestId },
      data: { status: 'VERIFIED', completedAt: now },
    });

    await this.updateInboxItemStatus(record.userId, dto.requestId, 'VERIFIED', true);

    try {
      await this.redis.publish(
        `user:${record.userId}`,
        JSON.stringify({
          type: 'LAJU_VERIFY_OTP_USED',
          requestId: dto.requestId,
          status: 'VERIFIED',
          timestamp: now.getTime(),
        })
      );
    } catch (_) {}

    this.webhookDispatcher.dispatch(app, 'otp.verified', {
      requestId: dto.requestId,
      status: 'VERIFIED',
      verifiedAt: now.toISOString(),
    });

    return {
      verified: true,
      requestId: dto.requestId,
      verifiedAt: now.toISOString(),
    };
  }

  async getOtpStatus(app: any, requestId: string) {
    const audit = await this.prisma.externalOtpAudit.findFirst({
      where: { requestId, appId: app.id },
    });
    if (!audit) {
      throw new NotFoundException('Request OTP tidak ditemukan');
    }

    let status = audit.status;
    if ((status === 'QUEUED' || status === 'DELIVERED') && new Date() > audit.expiresAt) {
      status = 'EXPIRED';
      this.prisma.externalOtpAudit
        .update({ where: { id: audit.id }, data: { status: 'EXPIRED' } })
        .catch(() => {});
    }

    return {
      requestId: audit.requestId,
      mode: audit.mode,
      purpose: audit.purpose,
      status,
      expiresAt: audit.expiresAt.toISOString(),
      deliveredAt: audit.deliveredAt?.toISOString() || null,
      completedAt: audit.completedAt?.toISOString() || null,
      createdAt: audit.createdAt.toISOString(),
    };
  }

  // ─── Phase 2: QR Pairing Anonim & Interactive Push Approval ───

  async createConnectSession(app: any, dto: CreateConnectSessionDto) {
    const ttlSeconds = Math.min(600, Math.max(60, dto.ttlSeconds ?? 300));
    const sessionToken = `laju_con_${crypto.randomBytes(16).toString('hex')}`;
    const expiresAt = Date.now() + ttlSeconds * 1000;

    const session: CachedConnectSession = {
      sessionToken,
      appId: app.id,
      appName: app.name,
      appDomain: app.domain,
      appLogoUrl: app.logoUrl,
      state: dto.state || null,
      status: 'PENDING',
      expiresAt,
    };

    await this.setEphemeral(`gw:connect:${sessionToken}`, session, ttlSeconds);

    return {
      sessionToken,
      deepLink: `laju://connect/${sessionToken}`,
      status: 'PENDING',
      expiresAt: new Date(expiresAt).toISOString(),
      ttlSeconds,
    };
  }

  async getConnectSessionStatus(app: any, sessionToken: string) {
    const session = await this.getEphemeral<CachedConnectSession>(`gw:connect:${sessionToken}`);
    if (!session || session.appId !== app.id) {
      return { sessionToken, status: 'EXPIRED' };
    }
    if (Date.now() > session.expiresAt && session.status === 'PENDING') {
      return { sessionToken, status: 'EXPIRED' };
    }
    return {
      sessionToken: session.sessionToken,
      status: session.status,
      state: session.state || null,
      ...(session.status === 'CONNECTED' ? { linkToken: session.linkToken } : {}),
      expiresAt: new Date(session.expiresAt).toISOString(),
    };
  }

  async sendAuthChallenge(app: any, dto: SendAuthChallengeDto, clientIp?: string) {
    const { user, link } = await this.resolveRecipientUser(
      app,
      dto.recipient,
      dto.recipientType
    );

    const maxPer5Min = Math.max(1, Number(app.maxOtpPerUser5Min) || 3);
    const allowed = await this.consumePairRateLimit(app.id, user.id, maxPer5Min);
    if (!allowed) {
      throw new HttpException(
        {
          statusCode: HttpStatus.TOO_MANY_REQUESTS,
          error: 'CHALLENGE_USER_RATE_LIMIT',
          message: `Batas permintaan persetujuan untuk pengguna ini (${maxPer5Min}x per 5 menit) telah tercapai`,
        },
        HttpStatus.TOO_MANY_REQUESTS
      );
    }

    const ttlSeconds = Math.min(300, Math.max(60, dto.ttlSeconds ?? 180));
    const now = new Date();
    const expiresAt = new Date(now.getTime() + ttlSeconds * 1000);
    const requestId = `chg_${crypto.randomBytes(12).toString('hex')}`;
    const purpose = dto.purpose || 'LOGIN';
    const { match, options } = this.generateNumberMatchOptions();

    const record: CachedChallengeRecord = {
      requestId,
      appId: app.id,
      appName: app.name,
      appDomain: app.domain,
      appLogoUrl: app.logoUrl,
      userId: user.id,
      purpose,
      numberMatch: match,
      numberOptions: options,
      ip: dto.ip || clientIp || null,
      location: dto.location || null,
      device: dto.device || null,
      status: 'QUEUED',
      expiresAt: expiresAt.getTime(),
    };

    await this.setEphemeral(`gw:chg:${requestId}`, record, ttlSeconds);

    await this.prisma.externalOtpAudit.create({
      data: {
        requestId,
        appId: app.id,
        userId: user.id,
        mode: 'PUSH_APPROVAL',
        purpose,
        status: 'QUEUED',
        clientIp: dto.ip || clientIp || null,
        expiresAt,
      },
    });

    if (link?.id) {
      this.prisma.externalAppLink
        .update({ where: { id: link.id }, data: { lastUsedAt: now } })
        .catch(() => {});
    }

    const eventPayload = {
      type: 'EXTERNAL_AUTH_CHALLENGE',
      requestId,
      appId: app.id,
      appName: app.name,
      appDomain: app.domain || null,
      appLogoUrl: app.logoUrl || null,
      purpose,
      numberOptions: options,
      ip: record.ip,
      location: record.location,
      device: record.device,
      status: 'QUEUED',
      expiresAt: expiresAt.toISOString(),
      expiresAtMs: expiresAt.getTime(),
      createdAt: now.toISOString(),
    };

    await this.pushInboxItem(user.id, eventPayload);

    await this.notifyUserRealtimeAndPush(
      user.id,
      eventPayload,
      `Permintaan Masuk — ${app.name}`,
      `Buka LAJU untuk menyetujui atau menolak permintaan ${purpose} dari ${app.name}.`
    );

    return {
      requestId,
      numberMatch: match,
      status: 'QUEUED',
      purpose,
      expiresAt: expiresAt.toISOString(),
      ttlSeconds,
    };
  }

  async getAuthChallengeStatus(app: any, requestId: string) {
    return this.getOtpStatus(app, requestId);
  }

  // ═══════════════════════════════════════════════════════════════════════
  // 2. MOBILE USER INTERNAL ENDPOINTS (/gateway/...)
  // ═══════════════════════════════════════════════════════════════════════

  async ackOtpDelivery(userId: string, requestId: string) {
    const now = new Date();
    const audit = await this.prisma.externalOtpAudit.findFirst({
      where: { requestId, userId },
      include: { app: true },
    });
    if (!audit) return { success: false };

    if (audit.status === 'QUEUED') {
      await this.prisma.externalOtpAudit.update({
        where: { id: audit.id },
        data: { status: 'DELIVERED', deliveredAt: now },
      });
      await this.updateInboxItemStatus(userId, requestId, 'DELIVERED');
      if (audit.app) {
        this.webhookDispatcher.dispatch(audit.app, 'otp.delivered', {
          requestId,
          status: 'DELIVERED',
          deliveredAt: now.toISOString(),
        });
      }
    }

    return { success: true, status: 'DELIVERED' };
  }

  async getVerifyInbox(userId: string) {
    const key = `gw:inbox:${userId}`;
    const items = (await this.getEphemeral<Array<Record<string, any>>>(key)) || [];
    const now = Date.now();
    return items.map((item) => {
      const expired = typeof item.expiresAtMs === 'number' && item.expiresAtMs <= now;
      if (expired && (item.status === 'QUEUED' || item.status === 'DELIVERED')) {
        return { ...item, status: 'EXPIRED', code: null };
      }
      if (item.status === 'VERIFIED' || item.status === 'REJECTED' || item.status === 'EXPIRED') {
        return { ...item, code: null };
      }
      return item;
    });
  }

  async previewConnectSession(sessionToken: string) {
    const session = await this.getEphemeral<CachedConnectSession>(`gw:connect:${sessionToken}`);
    if (!session || Date.now() > session.expiresAt || session.status !== 'PENDING') {
      throw new NotFoundException('Sesi QR koneksi tidak valid atau telah kedaluwarsa');
    }
    return {
      sessionToken: session.sessionToken,
      appId: session.appId,
      appName: session.appName,
      appDomain: session.appDomain || null,
      appLogoUrl: session.appLogoUrl || null,
      expiresAt: new Date(session.expiresAt).toISOString(),
    };
  }

  async confirmConnectSession(userId: string, sessionToken: string) {
    const key = `gw:connect:${sessionToken}`;
    const lockKey = `gw:connect:lock:${sessionToken}`;
    const session = await this.getEphemeral<CachedConnectSession>(key);
    if (!session || Date.now() > session.expiresAt || session.status !== 'PENDING') {
      throw new BadRequestException('Sesi QR koneksi tidak valid, sudah digunakan, atau kedaluwarsa');
    }

    // Atomic single-use claim on sessionToken
    const claimed = await this.delEphemeralAtomic(key);
    if (!claimed) {
      throw new BadRequestException('Sesi QR koneksi sudah diproses');
    }
    void lockKey;

    const app = await this.prisma.externalApp.findUnique({ where: { id: session.appId } });
    if (!app || app.status !== 'ACTIVE') {
      throw new ForbiddenException('Aplikasi mitra tidak aktif');
    }

    const linkToken = `laju_lnk_${crypto.randomBytes(20).toString('hex')}`;
    const now = new Date();

    const link = await this.prisma.externalAppLink.upsert({
      where: { appId_userId: { appId: app.id, userId } },
      update: {
        linkToken,
        status: 'ACTIVE',
        lastUsedAt: now,
      },
      create: {
        appId: app.id,
        userId,
        linkToken,
        status: 'ACTIVE',
        lastUsedAt: now,
      },
    });

    session.status = 'CONNECTED';
    session.linkToken = link.linkToken;
    session.userId = userId;
    await this.setEphemeral(key, session, 120);

    this.webhookDispatcher.dispatch(app, 'app.connected', {
      sessionToken,
      linkToken: link.linkToken,
      state: session.state || null,
      connectedAt: now.toISOString(),
    });

    return {
      success: true,
      appId: app.id,
      appName: app.name,
      appDomain: app.domain,
      connectedAt: now.toISOString(),
    };
  }

  async respondToAuthChallenge(
    userId: string,
    requestId: string,
    dto: RespondAuthChallengeDto
  ) {
    const key = `gw:chg:${requestId}`;
    const record = await this.getEphemeral<CachedChallengeRecord>(key);
    if (!record || record.userId !== userId) {
      throw new NotFoundException('Permintaan persetujuan tidak ditemukan atau telah kedaluwarsa');
    }

    if (Date.now() > record.expiresAt) {
      await this.delEphemeral(key);
      throw new BadRequestException('Permintaan persetujuan telah kedaluwarsa');
    }

    if (dto.action === 'APPROVE') {
      if (!dto.selectedNumber || dto.selectedNumber.trim() !== record.numberMatch) {
        throw new BadRequestException(
          'Angka verifikasi tidak cocok. Pastikan Anda memilih angka yang tampil di layar aplikasi eksternal.'
        );
      }
    }

    const claimed = await this.delEphemeralAtomic(key);
    if (!claimed) {
      throw new NotFoundException('Permintaan persetujuan sudah diproses atau kedaluwarsa');
    }
    const now = new Date();
    const finalStatus = dto.action === 'APPROVE' ? 'APPROVED' : 'REJECTED';

    await this.prisma.externalOtpAudit.updateMany({
      where: { requestId, userId },
      data: { status: finalStatus, completedAt: now },
    });

    await this.updateInboxItemStatus(userId, requestId, finalStatus, true);

    const app = await this.prisma.externalApp.findUnique({ where: { id: record.appId } });
    if (app) {
      const link = await this.prisma.externalAppLink.findUnique({
        where: { appId_userId: { appId: app.id, userId } },
        select: { linkToken: true },
      });
      this.webhookDispatcher.dispatch(
        app,
        finalStatus === 'APPROVED' ? 'auth.approved' : 'auth.rejected',
        {
          requestId,
          status: finalStatus,
          purpose: record.purpose,
          linkToken: link?.linkToken || null,
          respondedAt: now.toISOString(),
        }
      );
    }

    return {
      success: true,
      requestId,
      status: finalStatus,
    };
  }

  async listConnectedApps(userId: string) {
    const [links, recentAuditApps] = await Promise.all([
      this.prisma.externalAppLink.findMany({
        where: { userId },
        include: {
          app: {
            select: { id: true, name: true, slug: true, domain: true, logoUrl: true, status: true },
          },
        },
        orderBy: { updatedAt: 'desc' },
      }),
      this.prisma.externalOtpAudit.findMany({
        where: { userId },
        distinct: ['appId'],
        orderBy: { createdAt: 'desc' },
        take: 30,
        include: {
          app: {
            select: { id: true, name: true, slug: true, domain: true, logoUrl: true, status: true },
          },
        },
      }),
    ]);

    const merged = new Map<string, any>();
    for (const l of links) {
      merged.set(l.appId, {
        appId: l.app.id,
        name: l.app.name,
        domain: l.app.domain,
        logoUrl: l.app.logoUrl,
        appStatus: l.app.status,
        linkStatus: l.status,
        isPaired: l.status === 'ACTIVE',
        lastUsedAt: (l.lastUsedAt || l.updatedAt).toISOString(),
      });
    }
    for (const a of recentAuditApps) {
      if (!merged.has(a.appId)) {
        merged.set(a.appId, {
          appId: a.app.id,
          name: a.app.name,
          domain: a.app.domain,
          logoUrl: a.app.logoUrl,
          appStatus: a.app.status,
          linkStatus: 'ACTIVE',
          isPaired: false,
          lastUsedAt: a.createdAt.toISOString(),
        });
      }
    }

    return Array.from(merged.values());
  }

  async setUserAppBlockStatus(userId: string, appId: string, blocked: boolean) {
    const app = await this.prisma.externalApp.findUnique({ where: { id: appId } });
    if (!app) throw new NotFoundException('Aplikasi eksternal tidak ditemukan');

    const status = blocked ? 'BLOCKED' : 'ACTIVE';
    const existing = await this.prisma.externalAppLink.findUnique({
      where: { appId_userId: { appId, userId } },
    });

    if (existing) {
      await this.prisma.externalAppLink.update({
        where: { id: existing.id },
        data: { status },
      });
    } else {
      await this.prisma.externalAppLink.create({
        data: {
          appId,
          userId,
          linkToken: `laju_lnk_${crypto.randomBytes(20).toString('hex')}`,
          status,
        },
      });
    }

    return { success: true, appId, status };
  }

  async revokeUserAppLink(userId: string, appId: string) {
    await this.prisma.externalAppLink.updateMany({
      where: { appId, userId },
      data: { status: 'REVOKED' },
    });
    return { success: true, appId, status: 'REVOKED' };
  }

  // ═══════════════════════════════════════════════════════════════════════
  // 3. BACKOFFICE ADMIN MANAGEMENT (/admin/gateway/...)
  // ═══════════════════════════════════════════════════════════════════════

  private generateApiKeyPair() {
    const rawKey = `laju_live_${crypto.randomBytes(24).toString('hex')}`;
    const prefix = rawKey.slice(0, 16);
    const hash = hashApiKey(rawKey);
    return { rawKey, prefix, hash };
  }

  private generateWebhookSecret() {
    return `whsec_${crypto.randomBytes(24).toString('hex')}`;
  }

  private toSafeSlug(input: string): string {
    const base = input
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '-')
      .replace(/^-+|-+$/g, '')
      .slice(0, 32);
    return `${base || 'app'}-${crypto.randomBytes(3).toString('hex')}`;
  }

  private async invalidateAppCache(apiKeyHash?: string | null) {
    if (!apiKeyHash) return;
    try {
      await this.redis.del(`gw:app:${apiKeyHash}`);
    } catch (_) {}
  }

  async listExternalApps() {
    const twentyFourHoursAgo = new Date(Date.now() - 24 * 60 * 60 * 1000);
    const [apps, recentCounts] = await Promise.all([
      this.prisma.externalApp.findMany({
        orderBy: { createdAt: 'desc' },
        select: {
          id: true,
          name: true,
          slug: true,
          domain: true,
          logoUrl: true,
          apiKeyPrefix: true,
          webhookUrl: true,
          allowedIps: true,
          allowUsernameTarget: true,
          rateLimitPerMin: true,
          maxOtpPerUser5Min: true,
          status: true,
          createdAt: true,
          updatedAt: true,
          _count: {
            select: {
              links: true,
              otpAudits: true,
            },
          },
        },
      }),
      this.prisma.externalOtpAudit.groupBy({
        by: ['appId'],
        where: { createdAt: { gte: twentyFourHoursAgo } },
        _count: { id: true },
      }),
    ]);

    const countMap = new Map(recentCounts.map((r) => [r.appId, r._count.id]));
    return apps.map((a) => ({
      ...a,
      otpCount24h: countMap.get(a.id) ?? 0,
    }));
  }

  async getGatewayStats() {
    const twentyFourHoursAgo = new Date(Date.now() - 24 * 60 * 60 * 1000);
    const [totalApps, activeApps, totalLinks, totalOtps24h, byStatus, recentAudits] =
      await Promise.all([
        this.prisma.externalApp.count(),
        this.prisma.externalApp.count({ where: { status: 'ACTIVE' } }),
        this.prisma.externalAppLink.count({ where: { status: 'ACTIVE' } }),
        this.prisma.externalOtpAudit.count({ where: { createdAt: { gte: twentyFourHoursAgo } } }),
        this.prisma.externalOtpAudit.groupBy({
          by: ['status'],
          where: { createdAt: { gte: twentyFourHoursAgo } },
          _count: { id: true },
        }),
        this.prisma.externalOtpAudit.findMany({
          orderBy: { createdAt: 'desc' },
          take: 30,
          include: {
            app: { select: { id: true, name: true, domain: true } },
            user: { select: { id: true, username: true } },
          },
        }),
      ]);

    const statusCounts: Record<string, number> = {};
    for (const row of byStatus) {
      statusCounts[row.status] = row._count.id;
    }

    return {
      overview: {
        totalApps,
        activeApps,
        totalLinks,
        totalOtps24h,
        verified24h: (statusCounts['VERIFIED'] ?? 0) + (statusCounts['APPROVED'] ?? 0),
        delivered24h: statusCounts['DELIVERED'] ?? 0,
        expired24h: statusCounts['EXPIRED'] ?? 0,
        rejected24h: statusCounts['REJECTED'] ?? 0,
      },
      recentAudits: recentAudits.map((a) => ({
        id: a.id,
        requestId: a.requestId,
        appName: a.app.name,
        appDomain: a.app.domain,
        username: a.user.username,
        mode: a.mode,
        purpose: a.purpose,
        status: a.status,
        clientIp: a.clientIp,
        expiresAt: a.expiresAt,
        deliveredAt: a.deliveredAt,
        completedAt: a.completedAt,
        createdAt: a.createdAt,
      })),
    };
  }

  async createExternalApp(dto: CreateExternalAppDto, adminId?: string) {
    const { rawKey, prefix, hash } = this.generateApiKeyPair();
    const webhookSecret = this.generateWebhookSecret();
    const slug = dto.slug?.trim() ? dto.slug.trim().toLowerCase() : this.toSafeSlug(dto.name);

    const created = await this.prisma.externalApp.create({
      data: {
        name: dto.name.trim(),
        slug,
        domain: dto.domain?.trim() || null,
        logoUrl: dto.logoUrl?.trim() || null,
        apiKeyPrefix: prefix,
        apiKeyHash: hash,
        webhookUrl: dto.webhookUrl?.trim() || null,
        webhookSecret,
        allowedIps: (dto.allowedIps || []).map((ip) => ip.trim()).filter(Boolean),
        allowUsernameTarget: dto.allowUsernameTarget ?? true,
        rateLimitPerMin: dto.rateLimitPerMin ?? 60,
        maxOtpPerUser5Min: dto.maxOtpPerUser5Min ?? 3,
        status: 'ACTIVE',
        createdById: adminId || null,
      },
      select: {
        id: true,
        name: true,
        slug: true,
        domain: true,
        logoUrl: true,
        apiKeyPrefix: true,
        webhookUrl: true,
        allowedIps: true,
        allowUsernameTarget: true,
        rateLimitPerMin: true,
        maxOtpPerUser5Min: true,
        status: true,
        createdAt: true,
      },
    });

    return {
      app: created,
      // Shown ONCE on creation; only apiKeyHash is persisted in DB
      apiKey: rawKey,
      webhookSecret,
    };
  }

  async updateExternalApp(appId: string, dto: UpdateExternalAppDto) {
    const existing = await this.prisma.externalApp.findUnique({ where: { id: appId } });
    if (!existing) throw new NotFoundException('Aplikasi mitra tidak ditemukan');

    const updated = await this.prisma.externalApp.update({
      where: { id: appId },
      data: {
        ...(dto.name !== undefined ? { name: dto.name.trim() } : {}),
        ...(dto.domain !== undefined ? { domain: dto.domain.trim() || null } : {}),
        ...(dto.logoUrl !== undefined ? { logoUrl: dto.logoUrl.trim() || null } : {}),
        ...(dto.webhookUrl !== undefined ? { webhookUrl: dto.webhookUrl.trim() || null } : {}),
        ...(dto.allowedIps !== undefined
          ? { allowedIps: dto.allowedIps.map((ip) => ip.trim()).filter(Boolean) }
          : {}),
        ...(dto.allowUsernameTarget !== undefined
          ? { allowUsernameTarget: dto.allowUsernameTarget }
          : {}),
        ...(dto.rateLimitPerMin !== undefined ? { rateLimitPerMin: dto.rateLimitPerMin } : {}),
        ...(dto.maxOtpPerUser5Min !== undefined
          ? { maxOtpPerUser5Min: dto.maxOtpPerUser5Min }
          : {}),
        ...(dto.status !== undefined ? { status: dto.status } : {}),
      },
      select: {
        id: true,
        name: true,
        slug: true,
        domain: true,
        logoUrl: true,
        apiKeyPrefix: true,
        webhookUrl: true,
        allowedIps: true,
        allowUsernameTarget: true,
        rateLimitPerMin: true,
        maxOtpPerUser5Min: true,
        status: true,
        updatedAt: true,
      },
    });

    await this.invalidateAppCache(existing.apiKeyHash);
    return updated;
  }

  async rotateExternalAppKey(appId: string) {
    const existing = await this.prisma.externalApp.findUnique({ where: { id: appId } });
    if (!existing) throw new NotFoundException('Aplikasi mitra tidak ditemukan');

    const { rawKey, prefix, hash } = this.generateApiKeyPair();
    await this.prisma.externalApp.update({
      where: { id: appId },
      data: {
        apiKeyPrefix: prefix,
        apiKeyHash: hash,
      },
    });
    await this.invalidateAppCache(existing.apiKeyHash);

    return {
      success: true,
      appId,
      apiKeyPrefix: prefix,
      apiKey: rawKey, // Shown ONCE
    };
  }

  async rotateWebhookSecret(appId: string) {
    const existing = await this.prisma.externalApp.findUnique({ where: { id: appId } });
    if (!existing) throw new NotFoundException('Aplikasi mitra tidak ditemukan');

    const webhookSecret = this.generateWebhookSecret();
    await this.prisma.externalApp.update({
      where: { id: appId },
      data: { webhookSecret },
    });
    await this.invalidateAppCache(existing.apiKeyHash);

    return {
      success: true,
      appId,
      webhookSecret, // Shown ONCE
    };
  }

  async testExternalAppWebhook(appId: string) {
    const app = await this.prisma.externalApp.findUnique({ where: { id: appId } });
    if (!app) throw new NotFoundException('Aplikasi mitra tidak ditemukan');
    return this.webhookDispatcher.testWebhook(app);
  }

  async deleteExternalApp(appId: string) {
    const existing = await this.prisma.externalApp.findUnique({ where: { id: appId } });
    if (!existing) throw new NotFoundException('Aplikasi mitra tidak ditemukan');

    await this.prisma.externalApp.delete({ where: { id: appId } });
    await this.invalidateAppCache(existing.apiKeyHash);
    return { success: true };
  }
}
