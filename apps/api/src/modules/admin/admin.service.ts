import {
  Injectable,
  NotFoundException,
  ForbiddenException,
  BadRequestException,
  UnauthorizedException,
  Optional
} from '@nestjs/common';
import * as crypto from 'crypto';
import * as bcrypt from 'bcryptjs';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { GotifyService } from '../../infrastructure/gotify/gotify.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { SeaweedFsService } from '../../infrastructure/seaweedfs/seaweedfs.service';
import {
  RequestConversationAccessDto,
  AdminPasswordLoginDto,
  CreateAdminDto,
  UpdateAdminDto,
  ChangeAdminPasswordDto,
  ResetAdminPasswordDto,
  CreateWallpaperDto,
  UpdateWallpaperDto,
  CreateStickerPackDto,
  UpdateStickerPackDto,
  CreateStickerItemDto,
  SuspendUserDto,
  CreateAnnouncementDto,
  UpdateAnnouncementDto,
  UpdateAppConfigDto,
  ReviewReportDto,
  UpdateTicketDto,
  MaintenanceResetDto
} from './dto/admin.dto';

@Injectable()
export class AdminService {
  constructor(
    private readonly prisma: PrismaService,
    @Optional() private readonly gotifyService?: GotifyService,
    @Optional() private readonly redisService?: RedisService,
    @Optional() private readonly seaweedFs?: SeaweedFsService
  ) {}

  // Password-based authentication for Backoffice
  async loginWithPassword(dto: AdminPasswordLoginDto) {
    const identifier = dto.identifier.trim();

    // Auto-bootstrap: Check if ANY admin user exists. If not, auto-create initial Super Admin!
    const adminCount = await this.prisma.adminUser.count();
    if (adminCount === 0) {
      let superRole = await this.prisma.adminRole.findUnique({
        where: { name: 'Super Admin' }
      });
      if (!superRole) {
        superRole = await this.prisma.adminRole.create({
          data: {
            name: 'Super Admin',
            description: 'Universal administrative control'
          }
        });
      }
      const salt = await bcrypt.genSalt(10);
      const hash = await bcrypt.hash('admin12345', salt);
      await this.prisma.adminUser.create({
        data: {
          username: 'admin',
          email: 'admin@laju.chat',
          name: 'System Administrator',
          passwordHash: hash,
          roleId: superRole.id,
          isActive: true
        }
      });
    }

    // Find admin by username or email
    const admin = await this.prisma.adminUser.findFirst({
      where: {
        OR: [
          { username: { equals: identifier, mode: 'insensitive' } },
          { email: { equals: identifier, mode: 'insensitive' } }
        ]
      },
      include: {
        role: {
          include: {
            permissions: {
              include: { permission: true }
            }
          }
        }
      }
    });

    if (!admin) {
      throw new UnauthorizedException('Username atau password admin salah');
    }

    if (!admin.isActive) {
      throw new ForbiddenException('Akun admin Anda telah dinonaktifkan. Hubungi Super Admin.');
    }

    const isMatch = await bcrypt.compare(dto.password, admin.passwordHash);
    if (!isMatch) {
      throw new UnauthorizedException('Username atau password admin salah');
    }

    const sessionToken = crypto.randomBytes(32).toString('hex');
    const expiresAt = new Date(Date.now() + 8 * 60 * 60 * 1000); // 8 hours

    await this.prisma.adminSession.create({
      data: {
        adminId: admin.id,
        roleId: admin.roleId,
        tokenHash: sessionToken,
        expiresAt
      }
    });

    const permissions = admin.role.permissions.map((p) => p.permission.slug);

    return {
      sessionToken,
      admin: {
        id: admin.id,
        username: admin.username,
        email: admin.email,
        name: admin.name,
        roleId: admin.roleId,
        role: admin.role.name
      },
      permissions,
      expiresAt
    };
  }

  async getMe(adminId: string) {
    const admin = await this.prisma.adminUser.findUnique({
      where: { id: adminId },
      include: {
        role: {
          include: {
            permissions: {
              include: { permission: true }
            }
          }
        }
      }
    });

    if (!admin) {
      throw new NotFoundException('Admin user not found');
    }

    const permissions = admin.role.permissions.map((p) => p.permission.slug);

    return {
      id: admin.id,
      username: admin.username,
      email: admin.email,
      name: admin.name,
      isActive: admin.isActive,
      role: admin.role.name,
      roleId: admin.roleId,
      permissions
    };
  }

  async logout(token: string) {
    await this.prisma.adminSession.deleteMany({
      where: { tokenHash: token }
    });
    return { success: true };
  }

  async changeMyPassword(adminId: string, dto: ChangeAdminPasswordDto, currentToken?: string | null, ipAddress?: string) {
    const admin = await this.prisma.adminUser.findUnique({
      where: { id: adminId }
    });
    if (!admin) {
      throw new NotFoundException('Akun admin tidak ditemukan');
    }

    const isMatch = await bcrypt.compare(dto.currentPassword, admin.passwordHash);
    if (!isMatch) {
      throw new BadRequestException('Password lama yang Anda masukkan salah');
    }

    if (dto.newPassword.length < 6) {
      throw new BadRequestException('Password baru minimal 6 karakter');
    }

    const salt = await bcrypt.genSalt(10);
    const newPasswordHash = await bcrypt.hash(dto.newPassword, salt);

    await this.prisma.adminUser.update({
      where: { id: adminId },
      data: { passwordHash: newPasswordHash }
    });

    // Invalidate other active sessions for this admin, but preserve current session
    if (currentToken) {
      await this.prisma.adminSession.deleteMany({
        where: {
          adminId,
          tokenHash: { not: currentToken }
        }
      });
    }

    // Record in Audit Log
    try {
      await this.prisma.adminAuditEvent.create({
        data: {
          adminId,
          action: 'ADMIN_PASSWORD_CHANGED',
          resource: 'adminUser',
          resourceId: adminId,
          details: JSON.stringify({
            username: admin.username,
            reason: 'User changed their own administrative password',
            revokedOtherSessions: true
          }),
          ipAddress: ipAddress || 'unknown'
        }
      });
    } catch (_) {}

    return {
      success: true,
      message: 'Password berhasil diubah. Sesi Anda di perangkat/browser lain telah dicabut.'
    };
  }

  // Dashboard Aggregation Stats with Complete Analytics & Growth Metrics
  async getDashboardStats() {
    const now = new Date();
    const todayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const yesterdayStart = new Date(todayStart.getTime() - 24 * 60 * 60 * 1000);
    const sevenDaysAgo = new Date(todayStart.getTime() - 6 * 24 * 60 * 60 * 1000);
    const fourteenDaysAgo = new Date(todayStart.getTime() - 13 * 24 * 60 * 60 * 1000);
    const thirtyDaysAgo = new Date(todayStart.getTime() - 29 * 24 * 60 * 60 * 1000);
    const twentyFourHoursAgo = new Date(Date.now() - 24 * 60 * 60 * 1000);
    const fiveMinutesAgo = new Date(Date.now() - 5 * 60 * 1000);
    const fifteenMinutesAgo = new Date(Date.now() - 15 * 60 * 1000);

    const [
      totalUsers,
      activeUsers,
      suspendedUsers,
      totalDevices,
      totalConversations,
      totalGroups,
      totalMessages,
      totalWallpapers,
      totalStickerPacks,
      totalDownloads,
      downloadsToday,
      recentAuditLogs,
      onlineDevicesCount,
      activeCallsCount,
      recentMessagesCount,
      // New Users Metrics
      newUsersToday,
      newUsersYesterday,
      newUsersThisWeek,
      newUsersPrevWeek,
      newUsersThisMonth,
      // Messages Today
      messagesToday,
      // Active users (DAU/WAU/MAU)
      dauDevices,
      wauDevices,
      mauDevices,
      // Trust & Safety
      pendingReportsCount,
      totalReportsCount,
      atRiskUsersCount,
      healthyUsersCount,
      // Calls
      totalCallsToday,
      totalCalls,
      // Raw recent records for time-series aggregation
      recentUsers14d,
      recentMessages7d,
      platformsRaw,
      appVersionsRaw,
      messagesByTypeRaw
    ] = await Promise.all([
      this.prisma.user.count(),
      this.prisma.user.count({ where: { status: 'ACTIVE' } }),
      this.prisma.user.count({ where: { status: 'SUSPENDED' } }),
      this.prisma.device.count(),
      this.prisma.conversation.count(),
      this.prisma.conversation.count({ where: { type: 'GROUP' } }),
      this.prisma.message.count(),
      this.prisma.chatWallpaper.count(),
      this.prisma.stickerPack.count(),
      (this.prisma as any).downloadAnalyticsEvent?.count().catch(() => 0) ?? Promise.resolve(0),
      (this.prisma as any).downloadAnalyticsEvent?.count({ where: { createdAt: { gte: todayStart } } }).catch(() => 0) ?? Promise.resolve(0),
      this.prisma.adminAuditEvent.findMany({
        orderBy: { createdAt: 'desc' },
        take: 6
      }),
      this.prisma.device.count({
        where: {
          status: 'ACTIVE',
          lastSeenAt: { gte: fiveMinutesAgo }
        }
      }),
      this.prisma.call.count({
        where: {
          state: { in: ['CONNECTED', 'RINGING', 'INITIATED'] }
        }
      }),
      this.prisma.message.count({
        where: {
          createdAt: { gte: fifteenMinutesAgo }
        }
      }),
      // New Users
      this.prisma.user.count({ where: { createdAt: { gte: todayStart } } }),
      this.prisma.user.count({ where: { createdAt: { gte: yesterdayStart, lt: todayStart } } }),
      this.prisma.user.count({ where: { createdAt: { gte: sevenDaysAgo } } }),
      this.prisma.user.count({ where: { createdAt: { gte: fourteenDaysAgo, lt: sevenDaysAgo } } }),
      this.prisma.user.count({ where: { createdAt: { gte: thirtyDaysAgo } } }),
      // Messages Today
      this.prisma.message.count({ where: { createdAt: { gte: todayStart } } }),
      // Distinct active users (SQL COUNT(DISTINCT) instead of loading all rows into RAM)
      this.countDistinctActiveUsers(twentyFourHoursAgo),
      this.countDistinctActiveUsers(sevenDaysAgo),
      this.countDistinctActiveUsers(thirtyDaysAgo),
      // Trust and Safety
      (this.prisma as any).userReport.count({ where: { status: 'PENDING' } }),
      (this.prisma as any).userReport.count(),
      this.prisma.user.count({ where: { trustScore: { lt: 60 } } }),
      this.prisma.user.count({ where: { trustScore: { gte: 80 } } }),
      // Calls
      this.prisma.call.count({ where: { startedAt: { gte: todayStart } } }),
      this.prisma.call.count(),
      // Time series data aggregated in PostgreSQL (returns <= 14 rows instead of 100k+ rows)
      this.getDailyCounts('users', fourteenDaysAgo),
      this.getDailyCounts('messages', sevenDaysAgo),
      // Distributions
      (this.prisma.device as any).groupBy({
        by: ['platform'],
        _count: { id: true }
      }),
      (this.prisma.device as any).groupBy({
        by: ['appVersion'],
        _count: { id: true },
        orderBy: { _count: { id: 'desc' } },
        take: 5
      }),
      (this.prisma.message as any).groupBy({
        by: ['messageType'],
        _count: { id: true }
      })
    ]);

    const dau = Math.max(typeof dauDevices === 'number' ? dauDevices : (dauDevices as any).length, onlineDevicesCount);
    const wau = Math.max(typeof wauDevices === 'number' ? wauDevices : (wauDevices as any).length, dau);
    const mau = Math.max(typeof mauDevices === 'number' ? mauDevices : (mauDevices as any).length, wau);
    const stickinessRatio = mau > 0 ? Math.round((dau / mau) * 100) : (totalUsers > 0 ? Math.round((dau / totalUsers) * 100) : 0);

    let userGrowthRatePercent = 0;
    if (newUsersPrevWeek === 0) {
      userGrowthRatePercent = newUsersThisWeek > 0 ? 100 : 0;
    } else {
      userGrowthRatePercent = Math.round(((newUsersThisWeek - newUsersPrevWeek) / newUsersPrevWeek) * 100);
    }

    let dailyGrowthPercent = 0;
    if (newUsersYesterday === 0) {
      dailyGrowthPercent = newUsersToday > 0 ? 100 : 0;
    } else {
      dailyGrowthPercent = Math.round(((newUsersToday - newUsersYesterday) / newUsersYesterday) * 100);
    }

    // Build 14-day daily registrations time series
    const dailyRegistrations: { date: string; label: string; count: number }[] = [];
    for (let i = 13; i >= 0; i--) {
      const d = new Date(todayStart.getTime() - i * 24 * 60 * 60 * 1000);
      const dateStr = d.toISOString().split('T')[0];
      const count = recentUsers14d instanceof Map ? (recentUsers14d.get(dateStr) ?? 0) : 0;
      dailyRegistrations.push({
        date: dateStr,
        label: d.toLocaleDateString('id-ID', { day: 'numeric', month: 'short' }),
        count
      });
    }

    // Build 7-day daily messages time series
    const dailyMessages: { date: string; label: string; count: number }[] = [];
    for (let i = 6; i >= 0; i--) {
      const d = new Date(todayStart.getTime() - i * 24 * 60 * 60 * 1000);
      const dateStr = d.toISOString().split('T')[0];
      const count = recentMessages7d instanceof Map ? (recentMessages7d.get(dateStr) ?? 0) : 0;
      dailyMessages.push({
        date: dateStr,
        label: d.toLocaleDateString('id-ID', { day: 'numeric', month: 'short' }),
        count
      });
    }

    const onlineUsers = onlineDevicesCount;
    const offlineDevicesCount = Math.max(0, totalDevices - onlineDevicesCount);
    const communicatingUsers = (activeCallsCount * 2) + Math.min(recentMessagesCount, activeUsers);

    return {
      overview: {
        totalUsers,
        activeUsers,
        suspendedUsers,
        totalDevices,
        onlineDevices: onlineDevicesCount,
        offlineDevices: offlineDevicesCount,
        totalConversations,
        totalGroups,
        totalMessages,
        messagesToday,
        totalWallpapers,
        totalStickerPacks,
        totalDownloads: totalDownloads || 0,
        downloadsToday: downloadsToday || 0,
        onlineUsers,
        communicatingUsers,
        activeCalls: activeCallsCount,
        totalCallsToday,
        totalCalls

      },
      growth: {
        newUsersToday,
        newUsersYesterday,
        newUsersThisWeek,
        newUsersPrevWeek,
        newUsersThisMonth,
        userGrowthRatePercent,
        dailyGrowthPercent,
        dau,
        wau,
        mau,
        stickinessRatio
      },
      timeSeries: {
        dailyRegistrations,
        dailyMessages
      },
      distributions: {
        platforms: platformsRaw.map(p => ({
          platform: p.platform || 'UNKNOWN',
          count: p._count.id
        })),
        appVersions: appVersionsRaw.map(v => ({
          version: v.appVersion || 'v1.0.0',
          count: v._count.id
        })),
        messageTypes: messagesByTypeRaw.map(m => ({
          type: m.messageType || m.type || 'TEXT',
          count: m._count.id
        }))
      },
      trustAndSafety: {
        pendingReportsCount,
        totalReportsCount,
        atRiskUsersCount,
        healthyUsersCount
      },
      recentAuditLogs
    };
  }

  async trackDownloadEvent(data: {
    version?: string;
    source?: string;
    ip?: string;
    userAgent?: string;
    referrer?: string;
  }) {
    const userAgent = data.userAgent || '';
    let os = 'Android';
    if (/Windows/i.test(userAgent)) os = 'Windows';
    else if (/Macintosh|Mac OS/i.test(userAgent)) os = 'macOS';
    else if (/Linux/i.test(userAgent) && !/Android/i.test(userAgent)) os = 'Linux';
    else if (/iPhone|iPad|iPod/i.test(userAgent)) os = 'iOS';

    let browser = 'Browser';
    if (/Chrome/i.test(userAgent) && !/Edge|OPR/i.test(userAgent)) browser = 'Chrome';
    else if (/Firefox/i.test(userAgent)) browser = 'Firefox';
    else if (/Safari/i.test(userAgent) && !/Chrome/i.test(userAgent)) browser = 'Safari';
    else if (/Edge/i.test(userAgent)) browser = 'Edge';
    else if (/Opera|OPR/i.test(userAgent)) browser = 'Opera';

    try {
      if ((this.prisma as any).downloadAnalyticsEvent) {
        await (this.prisma as any).downloadAnalyticsEvent.create({
          data: {
            version: data.version || '1.0.0',
            source: data.source || 'PORTAL',
            ip: data.ip,
            userAgent: data.userAgent,
            os,
            browser,
            referrer: data.referrer,
          }
        });
      }
    } catch (_) {}

    return { success: true };
  }

  async getMarketingStats() {
    const now = new Date();
    const todayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const sevenDaysAgo = new Date(todayStart.getTime() - 6 * 24 * 60 * 60 * 1000);
    const fourteenDaysAgo = new Date(todayStart.getTime() - 13 * 24 * 60 * 60 * 1000);
    const thirtyDaysAgo = new Date(todayStart.getTime() - 29 * 24 * 60 * 60 * 1000);
    const twentyFourHoursAgo = new Date(Date.now() - 24 * 60 * 60 * 1000);

    const [
      totalDownloads,
      downloadsToday,
      downloadsThisWeek,
      downloadsThisMonth,
      totalUsers,
      newUsersToday,
      newUsersThisWeek,
      newUsersThisMonth,
      dauCount,
      deviceModelsRaw,
      osVersionsRaw,
      appVersionsRaw,
      recentDownloads14d,
      recentUsers14d,
      downloadSourcesRaw
    ] = await Promise.all([
      (this.prisma as any).downloadAnalyticsEvent?.count().catch(() => 0) ?? Promise.resolve(0),
      (this.prisma as any).downloadAnalyticsEvent?.count({ where: { createdAt: { gte: todayStart } } }).catch(() => 0) ?? Promise.resolve(0),
      (this.prisma as any).downloadAnalyticsEvent?.count({ where: { createdAt: { gte: sevenDaysAgo } } }).catch(() => 0) ?? Promise.resolve(0),
      (this.prisma as any).downloadAnalyticsEvent?.count({ where: { createdAt: { gte: thirtyDaysAgo } } }).catch(() => 0) ?? Promise.resolve(0),
      this.prisma.user.count(),
      this.prisma.user.count({ where: { createdAt: { gte: todayStart } } }),
      this.prisma.user.count({ where: { createdAt: { gte: sevenDaysAgo } } }),
      this.prisma.user.count({ where: { createdAt: { gte: thirtyDaysAgo } } }),
      this.countDistinctActiveUsers(twentyFourHoursAgo),
      this.prisma.device.groupBy({
        by: ['deviceModel'],
        _count: { id: true },
        where: { deviceModel: { not: null } },
        orderBy: { _count: { id: 'desc' } },
        take: 10
      }).catch(() => []),
      this.prisma.device.groupBy({
        by: ['osVersion'],
        _count: { id: true },
        where: { osVersion: { not: null } },
        orderBy: { _count: { id: 'desc' } },
        take: 8
      }).catch(() => []),
      this.prisma.device.groupBy({
        by: ['appVersion'],
        _count: { id: true },
        where: { appVersion: { not: null } },
        orderBy: { _count: { id: 'desc' } },
        take: 8
      }).catch(() => []),
      this.getDailyCounts('download_analytics_events', fourteenDaysAgo),
      this.getDailyCounts('users', fourteenDaysAgo),
      (this.prisma as any).downloadAnalyticsEvent?.groupBy({
        by: ['source'],
        _count: { id: true },
        orderBy: { _count: { id: 'desc' } }
      }).catch(() => []) ?? Promise.resolve([])
    ]);

    // Build 14-day download & registration trend
    const trend: { date: string; label: string; downloads: number; registrations: number }[] = [];
    for (let i = 13; i >= 0; i--) {
      const d = new Date(todayStart.getTime() - i * 24 * 60 * 60 * 1000);
      const dateStr = d.toISOString().split('T')[0];
      const dlCount = recentDownloads14d instanceof Map ? (recentDownloads14d.get(dateStr) ?? 0) : 0;
      const regCount = recentUsers14d instanceof Map ? (recentUsers14d.get(dateStr) ?? 0) : 0;
      trend.push({
        date: dateStr,
        label: d.toLocaleDateString('id-ID', { day: 'numeric', month: 'short' }),
        downloads: dlCount,
        registrations: regCount
      });
    }

    // Funnel calculations: Downloads -> Registered Users -> Active Users
    const conversionRatePercent = totalDownloads > 0 ? Math.min(100, Math.round((totalUsers / totalDownloads) * 100)) : 0;
    const activeRetentionPercent = totalUsers > 0 ? Math.min(100, Math.round((dauCount / totalUsers) * 100)) : 0;

    return {
      overview: {
        totalDownloads,
        downloadsToday,
        downloadsThisWeek,
        downloadsThisMonth,
        totalUsers,
        newUsersToday,
        newUsersThisWeek,
        newUsersThisMonth,
        dauCount,
        conversionRatePercent,
        activeRetentionPercent
      },
      trend,
      distributions: {
        deviceModels: (deviceModelsRaw || []).map((m: any) => ({
          model: m.deviceModel || 'Lainnya',
          count: m._count.id
        })),
        osVersions: (osVersionsRaw || []).map((o: any) => ({
          os: o.osVersion || 'Android',
          count: o._count.id
        })),
        appVersions: (appVersionsRaw || []).map((v: any) => ({
          version: v.appVersion || 'v1.0.0',
          count: v._count.id
        })),
        sources: (downloadSourcesRaw || []).map((s: any) => ({
          source: s.source || 'PORTAL',
          count: s._count.id
        }))
      }
    };
  }

  private async countDistinctActiveUsers(since: Date): Promise<number> {
    try {
      if (typeof (this.prisma as any).$queryRaw === 'function') {
        const rows = await (this.prisma as any).$queryRaw<Array<{ cnt: number | bigint }>>`
          SELECT COUNT(DISTINCT user_id)::int AS cnt FROM devices WHERE last_seen_at >= ${since}
        `;
        return Number(rows?.[0]?.cnt ?? 0);
      }
      const list = await this.prisma.device.findMany({
        where: { lastSeenAt: { gte: since } },
        select: { userId: true },
        distinct: ['userId'],
      });
      return list.length;
    } catch (_) {
      return 0;
    }
  }

  private async getDailyCounts(
    table: 'users' | 'messages' | 'download_analytics_events',
    since: Date
  ): Promise<Map<string, number>> {
    const map = new Map<string, number>();
    try {
      if (typeof (this.prisma as any).$queryRawUnsafe === 'function') {
        const rows = await (this.prisma as any).$queryRawUnsafe(
          `SELECT TO_CHAR(DATE_TRUNC('day', created_at AT TIME ZONE 'UTC'), 'YYYY-MM-DD') AS day, COUNT(*)::int AS cnt FROM "${table}" WHERE created_at >= $1 GROUP BY 1`,
          since
        );
        if (Array.isArray(rows)) {
          for (const row of rows) {
            if (row?.day) {
              map.set(String(row.day), Number(row.cnt ?? 0));
            }
          }
        }
      }
    } catch (_) {}
    return map;
  }

  private async invalidateAuthCacheForUser(userId: string) {
    if (typeof this.redisService?.del !== 'function') return;
    try {
      const devices = await this.prisma.device.findMany({
        where: { userId },
        select: { id: true },
      });
      const keys = [`auth:ok:${userId}:nodev`, ...devices.map((d) => `auth:ok:${userId}:${d.id}`)];
      await Promise.all(keys.map((k) => this.redisService!.del(k).catch(() => {})));
    } catch (_) {}
  }

  async listUsers() {
    return this.prisma.user.findMany({
      orderBy: { createdAt: 'desc' },
      take: 500,
      select: {
        id: true,
        username: true,
        status: true,
        suspendedReason: true,
        suspendedAt: true,
        trustScore: true,
        createdAt: true,
        updatedAt: true,
        _count: { select: { devices: true, messages: true } }
      }
    });
  }

  async listDeletedAccounts() {
    const events = await this.prisma.adminAuditEvent.findMany({
      where: { action: 'ACCOUNT_DELETED' },
      orderBy: { createdAt: 'desc' },
      take: 200
    });
    return events.map((e) => {
      let parsed: any = {};
      try {
        parsed = JSON.parse(e.details);
      } catch (_) {}
      return {
        id: e.id,
        userId: e.resourceId,
        username: parsed.username || 'Deleted Account',
        reason: parsed.reason || 'User requested deletion',
        deletedAt: parsed.deletedAt || e.createdAt.toISOString(),
        ipAddress: e.ipAddress || null,
        createdAt: e.createdAt
      };
    });
  }

  async suspendUser(userId: string, reason?: string) {
    const result = await this.prisma.$transaction([
      this.prisma.user.update({
        where: { id: userId },
        data: {
          status: 'SUSPENDED',
          suspendedReason: reason || 'Pelanggaran ketentuan layanan',
          suspendedAt: new Date()
        }
      }),
      this.prisma.session.deleteMany({
        where: { userId }
      })
    ]);
    await this.invalidateAuthCacheForUser(userId);
    return result;
  }

  async restoreUser(userId: string) {
    return this.prisma.user.update({
      where: { id: userId },
      data: {
        status: 'ACTIVE',
        suspendedReason: null,
        suspendedAt: null
      }
    });
  }

  async listDevices() {
    const fiveMinutesAgo = new Date(Date.now() - 5 * 60 * 1000);
    const devices = await this.prisma.device.findMany({
      include: {
        user: { select: { id: true, username: true } }
      },
      orderBy: { lastSeenAt: 'desc' },
      take: 500
    });

    return devices.map((d) => {
      const isOnline = d.status === 'ACTIVE' && d.lastSeenAt !== null && d.lastSeenAt >= fiveMinutesAgo;
      return {
        ...d,
        isOnline
      };
    });
  }

  async revokeDevice(deviceId: string) {
    const existing = await this.prisma.device.findUnique({
      where: { id: deviceId },
      select: { userId: true },
    });
    const result = await this.prisma.$transaction([
      this.prisma.device.update({
        where: { id: deviceId },
        data: { status: 'INACTIVE' }
      }),
      this.prisma.session.deleteMany({
        where: { deviceId }
      })
    ]);
    if (existing?.userId && typeof this.redisService?.del === 'function') {
      await this.redisService.del(`auth:ok:${existing.userId}:${deviceId}`).catch(() => {});
    }
    return result;
  }

  async listConversations() {
    return this.prisma.conversation.findMany({
      orderBy: { updatedAt: 'desc' },
      take: 200,
      include: {
        members: {
          include: { user: { select: { id: true, username: true } } }
        },
        _count: { select: { messages: true } }
      }
    });
  }

  async listGroups() {
    return this.prisma.conversation.findMany({
      where: { type: 'GROUP' },
      orderBy: { updatedAt: 'desc' },
      take: 200,
      include: {
        members: {
          include: { user: { select: { id: true, username: true } } }
        },
        _count: { select: { messages: true } }
      }
    });
  }

  // Controlled access workflow
  async requestConversationAccess(
    adminId: string,
    conversationId: string,
    dto: RequestConversationAccessDto
  ) {
    const conv = await this.prisma.conversation.findUnique({
      where: { id: conversationId }
    });
    if (!conv) {
      throw new NotFoundException('Conversation not found');
    }

    const validityMinutes = dto.validityMinutes || 30;
    const expiresAt = new Date(Date.now() + validityMinutes * 60 * 1000);

    // Generate isolated key release reference (do NOT store plaintext key or derive from ciphertext)
    const keyReleaseRef = `keyref-${crypto.randomBytes(16).toString('hex')}`;

    return this.prisma.conversationAccessGrant.create({
      data: {
        conversationId,
        requestedById: adminId,
        reason: dto.reason,
        status: 'PENDING',
        expiresAt,
        keyReleaseRef
      }
    });
  }

  async approveConversationAccess(approverAdminId: string, grantId: string) {
    const grant = await this.prisma.conversationAccessGrant.findUnique({
      where: { id: grantId }
    });

    if (!grant) {
      throw new NotFoundException('Access grant request not found');
    }

    // Dual approval: Requester cannot approve their own grant
    if (grant.requestedById === approverAdminId) {
      throw new ForbiddenException('Dual approval rule: Approver must be distinct from requester');
    }

    if (grant.status !== 'PENDING') {
      throw new BadRequestException(`Grant is already ${grant.status}`);
    }

    if (grant.expiresAt && new Date() > new Date(grant.expiresAt)) {
      throw new BadRequestException('Access grant request has expired');
    }

    return this.prisma.$transaction(async (tx) => {
      if (typeof (tx.conversationAccessGrant as any).updateMany === 'function') {
        const claimed = await (tx.conversationAccessGrant as any).updateMany({
          where: {
            id: grantId,
            status: 'PENDING',
            expiresAt: { gt: new Date() }
          },
          data: { status: 'APPROVED' }
        });
        if (claimed.count !== 1) {
          throw new BadRequestException('Access grant is already processed or expired');
        }
      }

      await tx.conversationAccessApproval.create({
        data: {
          grantId,
          approvedById: approverAdminId
        }
      });

      if (typeof (tx.conversationAccessGrant as any).updateMany === 'function') {
        return { ...grant, status: 'APPROVED' };
      }

      return tx.conversationAccessGrant.update({
        where: { id: grantId },
        data: { status: 'APPROVED' }
      });
    });
  }

  async readAuthorizedConversationMessages(adminId: string, conversationId: string) {
    // Check for valid approved grant
    const validGrant = await this.prisma.conversationAccessGrant.findFirst({
      where: {
        conversationId,
        status: 'APPROVED',
        expiresAt: { gt: new Date() },
        OR: [
          { requestedById: adminId },
          { approvals: { some: { approvedById: adminId } } }
        ]
      }
    });

    if (!validGrant) {
      throw new ForbiddenException(
        'Controlled access required. No active approved grant found for this admin/conversation.'
      );
    }

    const msgs = await this.prisma.message.findMany({
      where: { conversationId },
      orderBy: { sequence: 'desc' },
      take: 500,
      select: {
        id: true,
        sequence: true,
        senderUserId: true,
        senderDeviceId: true,
        ciphertext: true,
        nonce: true,
        messageType: true,
        state: true,
        createdAt: true
      }
    });
    return msgs.reverse();
  }

  async getLocationTrails() {
    return this.prisma.location.findMany({
      where: { expiresAt: { gt: new Date() } },
      include: { user: { select: { id: true, username: true } } },
      orderBy: { createdAt: 'desc' },
      take: 500
    });
  }

  async getSecurityEvents() {
    return this.prisma.securityEvent.findMany({
      orderBy: { createdAt: 'desc' },
      take: 100
    });
  }

  async getAuditLogs() {
    return this.prisma.adminAuditEvent.findMany({
      orderBy: { createdAt: 'desc' },
      take: 200
    });
  }

  // ─── ADMIN TEAM MANAGEMENT ──────────────────────────────────────
  async listAdmins() {
    const admins = await this.prisma.adminUser.findMany({
      orderBy: { createdAt: 'desc' },
      select: {
        id: true,
        name: true,
        username: true,
        email: true,
        isActive: true,
        roleId: true,
        createdAt: true,
        updatedAt: true,
        role: {
          select: {
            id: true,
            name: true,
            description: true,
            permissions: {
              select: {
                permission: {
                  select: { slug: true, description: true }
                }
              }
            }
          }
        },
        _count: {
          select: { sessions: true }
        }
      }
    });

    return admins.map((a) => ({
      ...a,
      role: a.role.name,
      roleDetails: a.role,
      permissions: a.role.permissions.map((p) => p.permission.slug)
    }));
  }

  async listRoles() {
    return this.prisma.adminRole.findMany({
      include: {
        permissions: {
          include: { permission: true }
        }
      }
    });
  }

  async createAdmin(dto: CreateAdminDto) {
    const existing = await this.prisma.adminUser.findFirst({
      where: {
        OR: [
          { username: { equals: dto.username, mode: 'insensitive' } },
          { email: { equals: dto.email, mode: 'insensitive' } }
        ]
      }
    });

    if (existing) {
      throw new BadRequestException('Username atau email sudah digunakan admin lain');
    }

    const salt = await bcrypt.genSalt(10);
    const passwordHash = await bcrypt.hash(dto.password, salt);

    const created = await this.prisma.adminUser.create({
      data: {
        name: dto.name,
        username: dto.username,
        email: dto.email.toLowerCase(),
        passwordHash,
        roleId: dto.roleId,
        isActive: true
      },
      include: {
        role: true
      }
    });

    return {
      id: created.id,
      name: created.name,
      username: created.username,
      email: created.email,
      role: created.role.name,
      isActive: created.isActive,
      createdAt: created.createdAt
    };
  }

  async updateAdmin(id: string, dto: UpdateAdminDto) {
    const admin = await this.prisma.adminUser.findUnique({
      where: { id }
    });
    if (!admin) {
      throw new NotFoundException('Admin user not found');
    }

    const data: any = {};
    if (dto.name !== undefined) data.name = dto.name;
    if (dto.username !== undefined) data.username = dto.username;
    if (dto.email !== undefined) data.email = dto.email.toLowerCase();
    if (dto.roleId !== undefined) data.roleId = dto.roleId;
    if (dto.isActive !== undefined) data.isActive = dto.isActive;

    if (dto.password) {
      const salt = await bcrypt.genSalt(10);
      data.passwordHash = await bcrypt.hash(dto.password, salt);
    }

    const shouldRevokeSessions =
      (dto.roleId !== undefined && dto.roleId !== admin.roleId) ||
      dto.isActive === false ||
      Boolean(dto.password);

    const updated = await this.prisma.$transaction(async (tx) => {
      const res = await tx.adminUser.update({
        where: { id },
        data,
        select: {
          id: true,
          name: true,
          username: true,
          email: true,
          isActive: true,
          role: { select: { id: true, name: true } },
          updatedAt: true
        }
      });

      if (shouldRevokeSessions) {
        await tx.adminSession.deleteMany({
          where: { adminId: id }
        });
      }

      return res;
    });

    return updated;
  }

  async resetAdminPassword(targetAdminId: string, dto: ResetAdminPasswordDto, performerAdminId: string, ipAddress?: string) {
    const targetAdmin = await this.prisma.adminUser.findUnique({
      where: { id: targetAdminId }
    });
    if (!targetAdmin) {
      throw new NotFoundException('Admin user not found');
    }

    if (dto.newPassword.length < 6) {
      throw new BadRequestException('Password baru minimal 6 karakter');
    }

    const salt = await bcrypt.genSalt(10);
    const passwordHash = await bcrypt.hash(dto.newPassword, salt);

    // Update password and revoke ALL active sessions for this target admin
    await this.prisma.$transaction([
      this.prisma.adminUser.update({
        where: { id: targetAdminId },
        data: { passwordHash }
      }),
      this.prisma.adminSession.deleteMany({
        where: { adminId: targetAdminId }
      })
    ]);

    // Record in Audit Log
    try {
      await this.prisma.adminAuditEvent.create({
        data: {
          adminId: performerAdminId,
          action: 'ADMIN_PASSWORD_RESET',
          resource: 'adminUser',
          resourceId: targetAdminId,
          details: JSON.stringify({
            targetUsername: targetAdmin.username,
            reason: 'Administrative password reset performed by administrator',
            revokedSessionsCount: 'all'
          }),
          ipAddress: ipAddress || 'unknown'
        }
      });
    } catch (_) {}

    return {
      success: true,
      message: `Password administrator "${targetAdmin.username}" berhasil di-reset. Semua sesi aktif akun tersebut telah dicabut.`
    };
  }

  async deleteAdmin(id: string) {
    const admin = await this.prisma.adminUser.findUnique({ where: { id } });
    if (!admin) throw new NotFoundException('Admin not found');

    // Prevent deleting the last active Super Admin
    if (admin.username === 'admin') {
      throw new BadRequestException('Akun admin utama tidak dapat dihapus');
    }

    return this.prisma.$transaction([
      this.prisma.adminSession.deleteMany({ where: { adminId: id } }),
      this.prisma.adminUser.delete({ where: { id } })
    ]);
  }

  // ─── WALLPAPER & BACKGROUND MANAGEMENT ──────────────────────────
  async listWallpapers() {
    return this.prisma.chatWallpaper.findMany({
      orderBy: [{ sortOrder: 'asc' }, { createdAt: 'desc' }]
    });
  }

  async getActiveWallpapers() {
    return this.prisma.chatWallpaper.findMany({
      where: { isActive: true },
      orderBy: [{ sortOrder: 'asc' }, { createdAt: 'desc' }]
    });
  }

  async createWallpaper(dto: CreateWallpaperDto) {
    // If set as default, unset other defaults
    if (dto.isDefault) {
      await this.prisma.chatWallpaper.updateMany({
        where: { isDefault: true },
        data: { isDefault: false }
      });
    }

    return this.prisma.chatWallpaper.create({
      data: {
        name: dto.name,
        category: dto.category || 'IMAGE',
        colorHex: dto.colorHex,
        imageUrl: dto.imageUrl,
        thumbnailUrl: dto.thumbnailUrl,
        isDefault: !!dto.isDefault,
        isActive: dto.isActive !== undefined ? dto.isActive : true,
        sortOrder: dto.sortOrder || 0
      }
    });
  }

  async updateWallpaper(id: string, dto: UpdateWallpaperDto) {
    if (dto.isDefault) {
      await this.prisma.chatWallpaper.updateMany({
        where: { isDefault: true, id: { not: id } },
        data: { isDefault: false }
      });
    }

    return this.prisma.chatWallpaper.update({
      where: { id },
      data: dto
    });
  }

  private extractBlobId(urlOrPath?: string | null): string | null {
    if (!urlOrPath) return null;
    const match = urlOrPath.match(/(?:asset-|status-|enc-|laju-)[a-zA-Z0-9_.-]+/);
    return match ? match[0] : null;
  }

  async deleteWallpaper(id: string) {
    const wp = await this.prisma.chatWallpaper.findUnique({ where: { id } });
    if (wp && wp.imageUrl) {
      const blobId = this.extractBlobId(wp.imageUrl);
      if (blobId && this.seaweedFs) {
        await this.seaweedFs.deleteBlob(blobId).catch(() => {});
      }
    }
    return this.prisma.chatWallpaper.delete({
      where: { id }
    });
  }

  // ─── STICKER PACK & STICKERS MANAGEMENT ─────────────────────────
  async listStickerPacks() {
    return this.prisma.stickerPack.findMany({
      orderBy: [{ sortOrder: 'asc' }, { createdAt: 'desc' }],
      include: {
        stickers: {
          orderBy: { createdAt: 'asc' }
        }
      }
    });
  }

  async getActiveStickerPacks() {
    return this.prisma.stickerPack.findMany({
      where: { isActive: true },
      orderBy: [{ sortOrder: 'asc' }, { createdAt: 'desc' }],
      include: {
        stickers: {
          orderBy: { createdAt: 'asc' }
        }
      }
    });
  }

  async createStickerPack(dto: CreateStickerPackDto) {
    return this.prisma.stickerPack.create({
      data: {
        name: dto.name,
        description: dto.description,
        publisher: dto.publisher,
        coverUrl: dto.coverUrl,
        isActive: dto.isActive !== undefined ? dto.isActive : true,
        sortOrder: dto.sortOrder || 0
      }
    });
  }

  async updateStickerPack(id: string, dto: UpdateStickerPackDto) {
    return this.prisma.stickerPack.update({
      where: { id },
      data: dto
    });
  }

  async deleteStickerPack(id: string) {
    const pack = await this.prisma.stickerPack.findUnique({
      where: { id },
      include: { stickers: true }
    });
    if (pack) {
      if (pack.coverUrl) {
        const coverBlob = this.extractBlobId(pack.coverUrl);
        if (coverBlob && this.seaweedFs) {
          await this.seaweedFs.deleteBlob(coverBlob).catch(() => {});
        }
      }
      for (const stk of pack.stickers) {
        if (stk.imageUrl) {
          const stkWp = this.extractBlobId(stk.imageUrl);
          if (stkWp && this.seaweedFs) {
            await this.seaweedFs.deleteBlob(stkWp).catch(() => {});
          }
        }
      }
    }
    return this.prisma.stickerPack.delete({
      where: { id }
    });
  }

  async addStickerItem(packId: string, dto: CreateStickerItemDto) {
    const pack = await this.prisma.stickerPack.findUnique({ where: { id: packId } });
    if (!pack) throw new NotFoundException('Sticker pack not found');

    return this.prisma.stickerItem.create({
      data: {
        packId,
        name: dto.name,
        imageUrl: dto.imageUrl,
        emoji: dto.emoji
      }
    });
  }

  async addBulkStickers(packId: string, items: CreateStickerItemDto[]) {
    const pack = await this.prisma.stickerPack.findUnique({ where: { id: packId } });
    if (!pack) throw new NotFoundException('Sticker pack not found');

    if (!items || items.length === 0) {
      return { count: 0 };
    }

    const created = await this.prisma.stickerItem.createMany({
      data: items.map(item => ({
        packId,
        name: item.name,
        imageUrl: item.imageUrl,
        emoji: item.emoji || null,
      }))
    });

    return { count: created.count };
  }

  async deleteStickerItem(id: string) {
    const item = await this.prisma.stickerItem.findUnique({ where: { id } });
    if (item && item.imageUrl) {
      const blobId = this.extractBlobId(item.imageUrl);
      if (blobId && this.seaweedFs) {
        await this.seaweedFs.deleteBlob(blobId).catch(() => {});
      }
    }
    return this.prisma.stickerItem.delete({
      where: { id }
    });
  }

  async updateStickerItem(
    id: string,
    dto: { name?: string; emoji?: string; imageUrl?: string }
  ) {
    const item = await this.prisma.stickerItem.findUnique({ where: { id } });
    if (!item) throw new NotFoundException('Sticker item not found');

    if (dto.imageUrl && dto.imageUrl !== item.imageUrl && item.imageUrl) {
      const oldBlob = this.extractBlobId(item.imageUrl);
      if (oldBlob && this.seaweedFs) {
        await this.seaweedFs.deleteBlob(oldBlob).catch(() => {});
      }
    }

    return this.prisma.stickerItem.update({
      where: { id },
      data: {
        ...(dto.name !== undefined && { name: dto.name }),
        ...(dto.emoji !== undefined && { emoji: dto.emoji }),
        ...(dto.imageUrl !== undefined && { imageUrl: dto.imageUrl })
      }
    });
  }

  // System Announcements & Push Broadcast
  async listAnnouncements() {
    const announcements = await this.prisma.systemAnnouncement.findMany({
      orderBy: { createdAt: 'desc' },
      take: 100
    });

    if (!this.redisService || announcements.length === 0) return announcements;

    const kvKeys = announcements.flatMap((a) => [
      `announcement:${a.id}:meta`,
      `announcement:${a.id}:target`,
    ]);
    let kvVals: (string | null)[] = [];
    try {
      if (typeof this.redisService.mget === 'function') {
        kvVals = await this.redisService.mget(kvKeys);
      } else {
        kvVals = await Promise.all(kvKeys.map((k) => this.redisService!.get(k).catch(() => null)));
      }
    } catch (_) {}

    let viewCounts: number[] = announcements.map(() => 0);
    try {
      const client = this.redisService.getClient();
      if (client && typeof client.pipeline === 'function') {
        const pipe = client.pipeline();
        for (const a of announcements) {
          pipe.scard(`announcement:${a.id}:views`);
        }
        const results = await pipe.exec();
        if (Array.isArray(results)) {
          viewCounts = results.map(([, val]) => Number(val ?? 0));
        }
      }
    } catch (_) {}

    return announcements.map((a, i) => {
      let meta: any = {};
      let target: any = { targetType: 'ALL' };
      const metaStr = kvVals[i * 2];
      const targetStr = kvVals[i * 2 + 1];
      if (metaStr) {
        try { meta = JSON.parse(metaStr); } catch (_) {}
      }
      if (targetStr) {
        try { target = JSON.parse(targetStr); } catch (_) {}
      }
      return { ...a, ...meta, ...target, viewsCount: viewCounts[i] ?? 0 };
    });
  }

  async getActiveAnnouncements(userId?: string) {
    const announcements = await this.prisma.systemAnnouncement.findMany({
      where: { isActive: true },
      orderBy: { createdAt: 'desc' },
      take: 50
    });

    if (!userId || !this.redisService || announcements.length === 0) {
      return announcements;
    }

    const keys = announcements.map((a) => `announcement:${a.id}:target`);
    let targetVals: (string | null)[] = [];
    try {
      if (typeof this.redisService.mget === 'function') {
        targetVals = await this.redisService.mget(keys);
      } else {
        targetVals = await Promise.all(keys.map((k) => this.redisService!.get(k).catch(() => null)));
      }
    } catch (_) {}

    return announcements.filter((a, idx) => {
      const targetMeta = targetVals[idx];
      if (!targetMeta) return true;
      try {
        const parsed = JSON.parse(targetMeta);
        if (parsed.targetType === 'ALL') return true;
        return Array.isArray(parsed.targetUserIds) && parsed.targetUserIds.includes(userId);
      } catch (_) {
        return true;
      }
    });
  }

  async createAnnouncement(dto: CreateAnnouncementDto) {
    const announcement = await this.prisma.systemAnnouncement.create({
      data: {
        title: dto.title,
        content: dto.content,
        type: dto.type || 'INFO',
        isActive: dto.isActive !== undefined ? dto.isActive : true
      }
    });

    const durationHours = dto.durationHours !== undefined ? dto.durationHours : 24;
    const expiresAt = durationHours > 0 ? new Date(Date.now() + durationHours * 3600 * 1000).toISOString() : null;

    if (this.redisService) {
      try {
        await this.redisService.set(
          `announcement:${announcement.id}:meta`,
          JSON.stringify({
            mediaType: dto.mediaType || 'TEXT',
            mediaUrl: dto.mediaUrl || null,
            backgroundColor: dto.backgroundColor || '#0F3E37',
            actionUrl: dto.actionUrl || null,
            actionTitle: dto.actionTitle || null,
            durationHours,
            expiresAt,
          })
        );
      } catch (_) {}
    }

    const targetType = (dto.targetType || 'ALL').toUpperCase();
    const announcementEventJson = JSON.stringify({
      type: 'SYSTEM_ANNOUNCEMENT',
      id: announcement.id,
      title: announcement.title,
      content: announcement.content,
      announcementType: announcement.type,
      targetType,
      createdAt: announcement.createdAt
    });

    let totalRecipients = 0;
    let pushDeliveredCount = 0;

    const dispatchTokenBatch = async (tokens: string[]) => {
      if (!this.gotifyService || tokens.length === 0) return 0;
      let sent = 0;
      const CHUNK = 10;
      for (let i = 0; i < tokens.length; i += CHUNK) {
        const chunk = tokens.slice(i, i + CHUNK);
        const results = await Promise.allSettled(
          chunk.map((tok) =>
            this.gotifyService!.sendPushNotification({
              targetToken: tok,
              title: `[Pengumuman] ${announcement.title}`,
              message: announcement.content,
              priority: 6
            })
          )
        );
        sent += results.filter((r) => r.status === 'fulfilled' && r.value).length;
      }
      return sent;
    };

    if (targetType === 'SPECIFIC' || targetType === 'BULK') {
      const rawIdentifiers = dto.targetUserIds || [];
      const cleanIdentifiers: string[] = [];

      for (const raw of rawIdentifiers) {
        if (!raw) continue;
        const trimmed = raw.trim();
        if (!trimmed) continue;
        cleanIdentifiers.push(trimmed);
        if (trimmed.startsWith('@')) {
          cleanIdentifiers.push(trimmed.substring(1));
        }
        const digits = trimmed.replace(/\D/g, '');
        if (digits.length >= 6) {
          cleanIdentifiers.push(digits);
          cleanIdentifiers.push(`+${digits}`);
        }
      }

      const matchedUsers =
        cleanIdentifiers.length > 0
          ? await this.prisma.user.findMany({
              where: {
                status: 'ACTIVE',
                OR: [
                  { id: { in: cleanIdentifiers } },
                  { username: { in: cleanIdentifiers, mode: 'insensitive' } },
                  { phoneNumber: { in: cleanIdentifiers } }
                ]
              },
              select: {
                id: true,
                devices: {
                  where: { status: 'ACTIVE' },
                  select: {
                    pushToken: true,
                    pushDevices: { select: { clientToken: true } }
                  }
                }
              }
            })
          : [];

      const targetUserIds = matchedUsers.map((u) => u.id);
      totalRecipients = matchedUsers.length;

      if (this.redisService) {
        await this.redisService
          .set(
            `announcement:${announcement.id}:target`,
            JSON.stringify({ targetType, targetUserIds, totalRecipients })
          )
          .catch(() => {});
      }

      if (dto.isActive !== false) {
        const uniqueTokens = new Set<string>();
        const redisClient = this.redisService?.getClient();
        for (const user of matchedUsers) {
          redisClient?.publish(`user:${user.id}`, announcementEventJson).catch(() => {});
          for (const dev of user.devices || []) {
            for (const pd of dev.pushDevices || []) {
              if (pd.clientToken) uniqueTokens.add(pd.clientToken);
            }
            if (dev.pushToken) uniqueTokens.add(dev.pushToken);
          }
        }
        pushDeliveredCount = await dispatchTokenBatch(Array.from(uniqueTokens));
      }
    } else {
      // ALL: avoid loading all users into RAM or storing huge UUID arrays in Redis
      totalRecipients = await this.prisma.user.count({ where: { status: 'ACTIVE' } });

      if (this.redisService) {
        await this.redisService
          .set(
            `announcement:${announcement.id}:target`,
            JSON.stringify({ targetType: 'ALL', totalRecipients })
          )
          .catch(() => {});
      }

      if (dto.isActive !== false) {
        // 1. Instant global Redis + single global Gotify broadcast
        if (this.redisService) {
          this.redisService.getClient().publish('announcements:global', announcementEventJson).catch(() => {});
        }
        if (this.gotifyService) {
          await this.gotifyService
            .sendPushNotification({
              title: `[Pengumuman] ${announcement.title}`,
              message: announcement.content,
              priority: 6
            })
            .catch(() => {});
          pushDeliveredCount = 1;
        }

        // 2. Non-blocking cursor-paginated fan-out to user:<id> & device tokens (constant memory)
        setImmediate(async () => {
          try {
            const PAGE_SIZE = 200;
            let cursorId: string | undefined;
            const redisClient = this.redisService?.getClient();

            while (true) {
              const batch = await this.prisma.user.findMany({
                where: { status: 'ACTIVE' },
                orderBy: { id: 'asc' },
                take: PAGE_SIZE,
                ...(cursorId ? { cursor: { id: cursorId }, skip: 1 } : {}),
                select: {
                  id: true,
                  devices: {
                    where: { status: 'ACTIVE' },
                    select: {
                      pushToken: true,
                      pushDevices: { select: { clientToken: true } }
                    }
                  }
                }
              });
              if (batch.length === 0) break;

              const batchTokens = new Set<string>();
              for (const user of batch) {
                redisClient?.publish(`user:${user.id}`, announcementEventJson).catch(() => {});
                for (const dev of user.devices || []) {
                  for (const pd of dev.pushDevices || []) {
                    if (pd.clientToken) batchTokens.add(pd.clientToken);
                  }
                  if (dev.pushToken) batchTokens.add(dev.pushToken);
                }
              }

              await dispatchTokenBatch(Array.from(batchTokens));
              cursorId = batch[batch.length - 1].id;
              if (batch.length < PAGE_SIZE) break;
            }
          } catch (_) {}
        });
      }
    }

    return {
      ...announcement,
      targetType,
      targetUserCount: totalRecipients,
      deliveredPushCount: pushDeliveredCount
    };
  }

  async updateAnnouncement(id: string, dto: UpdateAnnouncementDto) {
    const announcement = await this.prisma.systemAnnouncement.findUnique({ where: { id } });
    if (!announcement) throw new NotFoundException('Pengumuman tidak ditemukan');

    const prismaData: any = {};
    if (dto.title !== undefined) prismaData.title = dto.title;
    if (dto.content !== undefined) prismaData.content = dto.content;
    if (dto.type !== undefined) prismaData.type = dto.type;
    if (dto.isActive !== undefined) prismaData.isActive = dto.isActive;

    const updated = Object.keys(prismaData).length > 0
      ? await this.prisma.systemAnnouncement.update({
          where: { id },
          data: prismaData
        })
      : announcement;

    if (this.redisService) {
      try {
        const existingMetaStr = await this.redisService.get(`announcement:${id}:meta`);
        let meta = existingMetaStr ? JSON.parse(existingMetaStr) : {};
        if (dto.mediaType !== undefined) meta.mediaType = dto.mediaType;
        if (dto.mediaUrl !== undefined) meta.mediaUrl = dto.mediaUrl;
        if (dto.backgroundColor !== undefined) meta.backgroundColor = dto.backgroundColor;
        if (dto.actionUrl !== undefined) meta.actionUrl = dto.actionUrl;
        if (dto.actionTitle !== undefined) meta.actionTitle = dto.actionTitle;
        if (dto.durationHours !== undefined) {
          meta.durationHours = dto.durationHours;
          meta.expiresAt = dto.durationHours > 0
            ? new Date(Date.now() + dto.durationHours * 3600 * 1000).toISOString()
            : null;
        }
        await this.redisService.set(`announcement:${id}:meta`, JSON.stringify(meta));
      } catch (_) {}
    }

    return updated;
  }

  async deleteAnnouncement(id: string) {
    if (this.redisService) {
      try {
        const metaStr = await this.redisService.get(`announcement:${id}:meta`);
        if (metaStr) {
          const meta = JSON.parse(metaStr);
          if (meta.mediaUrl) {
            const blobId = this.extractBlobId(meta.mediaUrl);
            if (blobId && this.seaweedFs) {
              await this.seaweedFs.deleteBlob(blobId).catch(() => {});
            }
          }
        }
        await this.redisService.del(`announcement:${id}:meta`);
        await this.redisService.del(`announcement:${id}:target`);
        await this.redisService.del(`announcement:${id}:views`);
      } catch (_) {}
    }
    return this.prisma.systemAnnouncement.delete({
      where: { id }
    });
  }

  // App System Config
  async getAppConfig() {
    let config = await this.prisma.appSystemConfig.findUnique({
      where: { id: 'global' }
    });
    if (!config) {
      config = await this.prisma.appSystemConfig.create({
        data: {
          id: 'global',
          minAndroidVersion: '1.0.0',
          latestAndroidVersion: '1.0.0',
          minIosVersion: '1.0.0',
          latestIosVersion: '1.0.0',
          playStoreUrl: 'market://details?id=com.laju.mobile',
          appStoreUrl: 'https://apps.apple.com/app/laju/id6740000000',
          forceUpdate: false,
          maintenanceMode: false,
          maintenanceMessage: 'Sistem sedang dalam pemeliharaan berkala. Silakan coba kembali beberapa saat lagi.'
        }
      });
    }
    return config;
  }

  async updateAppConfig(dto: UpdateAppConfigDto) {
    await this.getAppConfig(); // ensure exists
    const data: Record<string, any> = { ...dto };
    if (dto.releaseNotes !== undefined) {
      const trimmed = dto.releaseNotes.trim();
      data.releaseNotes = trimmed.length > 0 ? trimmed : null;
    }
    return this.prisma.appSystemConfig.update({
      where: { id: 'global' },
      data
    });
  }

  // ─── USER REPORTS & MODERATION ────────────────────────────────────
  async listReports(status?: string, page: number = 1, limit: number = 20) {
    const where: any = {};
    if (status && status !== 'ALL') {
      where.status = status;
    }

    const skip = (page - 1) * limit;

    const [reports, total] = await Promise.all([
      (this.prisma as any).userReport.findMany({
        where,
        include: {
          reporter: { select: { id: true, username: true } },
          reportedUser: { select: { id: true, username: true, trustScore: true, status: true } }
        },
        orderBy: { createdAt: 'desc' },
        skip,
        take: limit
      }),
      (this.prisma as any).userReport.count({ where })
    ]);

    return {
      data: reports,
      total,
      page,
      limit,
      totalPages: Math.ceil(total / limit)
    };
  }

  async reviewReport(reportId: string, adminId: string, dto: ReviewReportDto) {
    const report = await (this.prisma as any).userReport.findUnique({
      where: { id: reportId },
      include: { reportedUser: true }
    });

    if (!report) {
      throw new NotFoundException('Laporan tidak ditemukan');
    }

    if (report.status !== 'PENDING') {
      throw new BadRequestException(`Laporan sudah pernah ditinjau (Status: ${report.status})`);
    }

    if (dto.action === 'APPROVE') {
      const deduction = dto.scoreDeduction ?? report.scoreDeduction ?? 10;
      const currentScore = report.reportedUser?.trustScore ?? 100;
      const newScore = Math.max(0, currentScore - deduction);

      const updateData: any = {
        trustScore: newScore
      };

      if (dto.suspendUser || newScore <= 20) {
        updateData.status = 'SUSPENDED';
        updateData.suspendedReason = dto.reviewNotes || `Sanksi laporan pelanggaran (${report.category})`;
        updateData.suspendedAt = new Date();
      }

      await this.prisma.user.update({
        where: { id: report.reportedUserId },
        data: updateData
      });

      if (updateData.status === 'SUSPENDED') {
        await this.prisma.session.deleteMany({
          where: { userId: report.reportedUserId }
        });
      }

      const updatedReport = await (this.prisma as any).userReport.update({
        where: { id: reportId },
        data: {
          status: 'APPROVED',
          scoreDeduction: deduction,
          reviewNotes: dto.reviewNotes,
          reviewedAt: new Date(),
          reviewedBy: adminId
        },
        include: {
          reporter: { select: { id: true, username: true } },
          reportedUser: { select: { id: true, username: true, trustScore: true, status: true } }
        }
      });

      return {
        success: true,
        message: `Laporan disetujui. Skor kepercayaan dipotong ${deduction} poin (Skor baru: ${newScore}).`,
        report: updatedReport
      };
    } else {
      const updatedReport = await (this.prisma as any).userReport.update({
        where: { id: reportId },
        data: {
          status: 'REJECTED',
          reviewNotes: dto.reviewNotes,
          reviewedAt: new Date(),
          reviewedBy: adminId
        },
        include: {
          reporter: { select: { id: true, username: true } },
          reportedUser: { select: { id: true, username: true, trustScore: true, status: true } }
        }
      });

      return {
        success: true,
        message: 'Laporan ditolak / diabaikan.',
        report: updatedReport
      };
    }
  }

  // ─── USER DETAILS INSPECTOR ──────────────────────────────────────
  async getUserDetails(userId: string) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      include: {
        devices: {
          orderBy: { lastSeenAt: 'desc' }
        },
        _count: {
          select: {
            devices: true,
            messages: true,
            conversationMembers: true,
            reportsReceived: true,
            reportsMade: true,
            sessions: true
          }
        }
      }
    });

    if (!user) {
      throw new NotFoundException('Pengguna tidak ditemukan');
    }

    return {
      id: user.id,
      username: user.username,
      phoneNumber: user.phoneNumber ? `${user.phoneNumber.substring(0, 4)}****${user.phoneNumber.slice(-4)}` : null,
      email: user.email ? `${user.email.substring(0, 3)}***@${user.email.split('@')[1] || ''}` : null,
      status: user.status,
      suspendedReason: user.suspendedReason,
      suspendedAt: user.suspendedAt,
      trustScore: user.trustScore,
      twoFactorEnabled: user.twoFactorEnabled,
      createdAt: user.createdAt,
      updatedAt: user.updatedAt,
      devices: user.devices.map(d => ({
        id: d.id,
        name: d.name,
        deviceModel: d.deviceModel,
        platform: d.platform,
        osVersion: d.osVersion,
        appVersion: d.appVersion,
        registrationIp: d.registrationIp,
        status: d.status,
        createdAt: d.createdAt,
        lastSeenAt: d.lastSeenAt
      })),
      counts: user._count
    };
  }

  // ─── SUPPORT TICKETS MANAGEMENT ─────────────────────────────────
  async listTickets(
    status?: string,
    priority?: string,
    category?: string,
    search?: string,
    page: number = 1,
    limit: number = 20
  ) {
    const where: any = {};
    if (status && status !== 'ALL') {
      where.status = status;
    }
    if (priority && priority !== 'ALL') {
      where.priority = priority;
    }
    if (category && category !== 'ALL') {
      where.category = category;
    }
    if (search && search.trim()) {
      const q = search.trim();
      where.OR = [
        { ticketCode: { contains: q, mode: 'insensitive' } },
        { subject: { contains: q, mode: 'insensitive' } },
        { message: { contains: q, mode: 'insensitive' } },
        { user: { username: { contains: q, mode: 'insensitive' } } },
      ];
    }

    const skip = (page - 1) * limit;

    const [tickets, total, openCount, inProgressCount, resolvedCount, closedCount] = await Promise.all([
      (this.prisma as any).supportTicket.findMany({
        where,
        include: {
          user: {
            select: { id: true, username: true, email: true, phoneNumber: true, trustScore: true }
          },
          assignedTo: {
            select: { id: true, name: true, username: true }
          }
        },
        orderBy: { createdAt: 'desc' },
        skip,
        take: limit,
      }),
      (this.prisma as any).supportTicket.count({ where }),
      (this.prisma as any).supportTicket.count({ where: { status: 'OPEN' } }),
      (this.prisma as any).supportTicket.count({ where: { status: 'IN_PROGRESS' } }),
      (this.prisma as any).supportTicket.count({ where: { status: 'RESOLVED' } }),
      (this.prisma as any).supportTicket.count({ where: { status: 'CLOSED' } }),
    ]);

    return {
      data: tickets,
      total,
      page,
      limit,
      totalPages: Math.ceil(total / limit),
      counts: {
        open: openCount,
        inProgress: inProgressCount,
        resolved: resolvedCount,
        closed: closedCount,
      }
    };
  }

  async getTicketDetails(id: string) {
    const ticket = await (this.prisma as any).supportTicket.findFirst({
      where: {
        OR: [
          { id },
          { ticketCode: id }
        ]
      },
      include: {
        user: {
          select: {
            id: true,
            username: true,
            email: true,
            phoneNumber: true,
            trustScore: true,
            status: true,
            createdAt: true,
          }
        },
        assignedTo: {
          select: { id: true, name: true, username: true }
        }
      }
    });

    if (!ticket) {
      throw new NotFoundException('Tiket bantuan tidak ditemukan');
    }

    return ticket;
  }

  async updateTicket(id: string, adminId: string, dto: UpdateTicketDto) {
    const ticket = await (this.prisma as any).supportTicket.findUnique({
      where: { id },
      include: { user: true }
    });

    if (!ticket) {
      throw new NotFoundException('Tiket bantuan tidak ditemukan');
    }

    const updateData: any = {};
    if (dto.status !== undefined) {
      updateData.status = dto.status;
      if (dto.status === 'RESOLVED' && !ticket.resolvedAt) {
        updateData.resolvedAt = new Date();
      }
    }
    if (dto.priority !== undefined) {
      updateData.priority = dto.priority;
    }
    if (dto.adminNotes !== undefined) {
      updateData.adminNotes = dto.adminNotes;
    }
    if (dto.responseMessage !== undefined) {
      updateData.responseMessage = dto.responseMessage;
    }
    if (dto.assignedToId !== undefined) {
      updateData.assignedToId = dto.assignedToId;
    } else if (!ticket.assignedToId && adminId) {
      updateData.assignedToId = adminId;
    }

    const updated = await (this.prisma as any).supportTicket.update({
      where: { id },
      data: updateData,
      include: {
        user: {
          select: { id: true, username: true, email: true, phoneNumber: true, trustScore: true }
        },
        assignedTo: {
          select: { id: true, name: true, username: true }
        }
      }
    });

    // Notify user via Push Notification & Redis Event
    try {
      const title = `[LAJU Dukungan] Tiket ${ticket.ticketCode}`;
      const message = dto.responseMessage
        ? `Tanggapan: ${dto.responseMessage}`
        : `Status tiket diperbarui menjadi: ${dto.status || ticket.status}`;

      if (this.redisService) {
        await this.redisService.publish(
          `user:${ticket.userId}:events`,
          JSON.stringify({
            type: 'SUPPORT_TICKET_UPDATE',
            ticketId: ticket.id,
            ticketCode: ticket.ticketCode,
            status: updated.status,
            priority: updated.priority,
            responseMessage: updated.responseMessage,
            updatedAt: updated.updatedAt,
          })
        );
      }

      if (this.gotifyService) {
        const activeDevices = await this.prisma.device.findMany({
          where: { userId: ticket.userId, status: 'ACTIVE' },
          select: { pushToken: true }
        });
        for (const device of activeDevices) {
          if (device.pushToken) {
            await this.gotifyService.sendPushNotification({
              targetToken: device.pushToken,
              title,
              message,
              priority: 7
            }).catch(() => {});
          }
        }
      }
    } catch (_) {}

    return {
      success: true,
      message: 'Tiket bantuan berhasil diperbarui.',
      data: updated
    };
  }

  // ─── DATA MAINTENANCE & RESET TOOLS (DEVELOPMENT & ADMIN) ─────────

  async getMaintenanceStats() {
    const [
      totalUsers,
      totalDevices,
      totalDirectConversations,
      totalGroupConversations,
      totalMessages,
      totalStories,
      totalCalls,
      totalWallpapers,
      totalStickerPacks,
      totalStickers,
      totalAdmins,
    ] = await Promise.all([
      this.prisma.user.count(),
      this.prisma.device.count(),
      this.prisma.conversation.count({ where: { type: 'PERSONAL' } }),
      this.prisma.conversation.count({ where: { type: 'GROUP' } }),
      this.prisma.message.count(),
      this.prisma.userStatusStory.count(),
      this.prisma.call.count(),
      this.prisma.chatWallpaper.count(),
      this.prisma.stickerPack.count(),
      this.prisma.stickerItem.count(),
      this.prisma.adminUser.count(),
    ]);

    return {
      totalUsers,
      totalDevices,
      totalDirectConversations,
      totalGroupConversations,
      totalMessages,
      totalStories,
      totalCalls,
      totalWallpapers,
      totalStickerPacks,
      totalStickers,
      totalAdmins,
    };
  }

  async reseedDefaults() {
    const permissions = [
      { slug: 'conversation.metadata.read', description: 'Read conversation metadata' },
      { slug: 'conversation.content.request', description: 'Request access to conversation plaintext' },
      { slug: 'conversation.content.approve', description: 'Approve access request to conversation plaintext' },
      { slug: 'location.read.coarse', description: 'Read coarse location' },
      { slug: 'location.read.precise', description: 'Read precise location' },
      { slug: 'location.export', description: 'Export location trails' },
      { slug: 'device.revoke', description: 'Revoke device access' },
      { slug: 'user.suspend', description: 'Suspend user account' },
      { slug: 'incident.contain.account', description: 'Contain account in incident' },
      { slug: 'incident.contain.device', description: 'Contain device in incident' },
      { slug: 'incident.wipe.application_data', description: 'Order wipe of application encrypted data' },
      { slug: 'call.metadata.read', description: 'Read call metadata' },
      { slug: 'audit.read', description: 'Read audit logs' },
      { slug: 'retention.manage', description: 'Manage retention policies' },
      { slug: 'admin_role.manage', description: 'Manage admin roles and permissions' }
    ];

    const roles = [
      {
        name: 'Super Admin',
        description: 'Universal administrative control',
        permissions: permissions.map((p) => p.slug)
      },
      {
        name: 'Security Admin',
        description: 'Security and incident containment specialist',
        permissions: [
          'incident.contain.account',
          'incident.contain.device',
          'incident.wipe.application_data',
          'device.revoke',
          'user.suspend',
          'audit.read'
        ]
      },
      {
        name: 'Conversation Investigator',
        description: 'Authorized investigator for sensitive conversations',
        permissions: [
          'conversation.metadata.read',
          'conversation.content.request',
          'audit.read'
        ]
      },
      {
        name: 'Auditor',
        description: 'Compliance and security audit',
        permissions: ['audit.read', 'conversation.metadata.read', 'call.metadata.read']
      }
    ];

    // 1. Seed / Upsert Permissions
    for (const perm of permissions) {
      await this.prisma.adminPermission.upsert({
        where: { slug: perm.slug },
        update: { description: perm.description },
        create: perm
      });
    }

    // 2. Seed / Upsert Roles
    let superAdminRoleId = '';
    for (const role of roles) {
      const createdRole = await this.prisma.adminRole.upsert({
        where: { name: role.name },
        update: { description: role.description },
        create: { name: role.name, description: role.description }
      });

      if (role.name === 'Super Admin') {
        superAdminRoleId = createdRole.id;
      }

      for (const permSlug of role.permissions) {
        const perm = await this.prisma.adminPermission.findUnique({ where: { slug: permSlug } });
        if (perm) {
          await this.prisma.adminRolePermission.upsert({
            where: {
              roleId_permissionId: {
                roleId: createdRole.id,
                permissionId: perm.id
              }
            },
            update: {},
            create: {
              roleId: createdRole.id,
              permissionId: perm.id
            }
          });
        }
      }
    }

    // 3. Super Admin User default (hanya jika belum ada admin)
    let superAdminCreated = false;
    if (superAdminRoleId) {
      const existingSuperAdmin = await this.prisma.adminUser.findFirst({
        where: { role: { name: 'Super Admin' } }
      });
      if (!existingSuperAdmin) {
        const salt = await bcrypt.genSalt(10);
        const passwordHash = await bcrypt.hash('admin12345', salt);
        await this.prisma.adminUser.create({
          data: {
            username: 'admin',
            email: 'admin@laju.chat',
            name: 'System Administrator',
            passwordHash,
            roleId: superAdminRoleId,
            isActive: true
          }
        });
        superAdminCreated = true;
      }
    }

    // 4. Default Wallpapers (HANYA DITAMBAHKAN JIKA BELUM ADA, TIDAK AKAN MENGHAPUS / MENIMPA WALLPAPER KUSTOM)
    const defaultWallpapers = [
      { name: 'Default Minimalist', category: 'SOLID', colorHex: '#0F172A', isDefault: true, sortOrder: 1 },
      { name: 'Warm Amber Sand', category: 'SOLID', colorHex: '#78350F', isDefault: false, sortOrder: 2 },
      { name: 'Emerald Forest', category: 'SOLID', colorHex: '#064E3B', isDefault: false, sortOrder: 3 },
      { name: 'Deep Midnight Slate', category: 'GRADIENT', colorHex: '#1E1B4B', isDefault: false, sortOrder: 4 }
    ];
    let newWallpapersAdded = 0;
    for (const wp of defaultWallpapers) {
      const existing = await this.prisma.chatWallpaper.findFirst({ where: { name: wp.name } });
      if (!existing) {
        await this.prisma.chatWallpaper.create({ data: wp });
        newWallpapersAdded++;
      }
    }

    // 5. Default Sticker Pack (HANYA DITAMBAHKAN JIKA BELUM ADA, TIDAK AKAN MENGHAPUS / MENIMPA STIKER KUSTOM)
    let newStickerPackAdded = false;
    const existingCatPack = await this.prisma.stickerPack.findUnique({ where: { id: 'pack-cat-vibes' } });
    if (!existingCatPack) {
      await this.prisma.stickerPack.create({
        data: {
          id: 'pack-cat-vibes',
          name: 'Cat Vibes Official',
          description: 'Stiker kucing ekspresif dan lucu untuk obrolan harian',
          publisher: 'LAJU Creative Team',
          coverUrl: '/assets/stickers/cat_cheer.png',
          sortOrder: 1,
          isActive: true,
          stickers: {
            create: [
              { name: 'Cat Thumbs Up', imageUrl: '/assets/stickers/cat_thumbs_up.png', emoji: '👍' },
              { name: 'Cat Cool', imageUrl: '/assets/stickers/cat_cool.png', emoji: '😎' },
              { name: 'Cat Cheer', imageUrl: '/assets/stickers/cat_cheer.png', emoji: '🎉' }
            ]
          }
        }
      });
      newStickerPackAdded = true;
    }

    return {
      permissionsSynced: permissions.length,
      superAdminCreated,
      newWallpapersAdded,
      newStickerPackAdded,
      message: 'Re-seed data default berhasil. Seluruh aset Wallpaper & Stiker tetap terlindungi dan utuh.'
    };
  }

  async executeMaintenanceReset(
    dto: MaintenanceResetDto,
    adminId: string,
    ipAddress?: string
  ) {
    if (!dto.confirmationCode || dto.confirmationCode.trim().toUpperCase() !== 'RESET') {
      throw new BadRequestException('Kode konfirmasi tidak valid. Harap ketik "RESET" untuk mengonfirmasi tindakan ini.');
    }

    const results: Record<string, any> = {};

    // Akun Play Store Review & akun sistem bawaan yang selalu dilindungi saat Wipe Users
    const PROTECTED_REVIEW_USERNAMES = ['playstore_reviewer', 'laju_support', 'laju_verify'];
    let protectedUsers: Array<{ id: string; username: string }> = [];
    let protectedUserIds: string[] = [];
    let protectedConvIds: string[] = [];

    if (dto.wipeAllUsers) {
      protectedUsers = await this.prisma.user.findMany({
        where: { username: { in: PROTECTED_REVIEW_USERNAMES } },
        select: { id: true, username: true }
      });
      protectedUserIds = protectedUsers.map((u) => u.id);

      if (protectedUserIds.length > 0) {
        const reviewerConvs = await this.prisma.conversation.findMany({
          where: {
            type: 'PERSONAL',
            members: {
              some: { userId: { in: protectedUserIds } },
              every: { userId: { in: protectedUserIds } }
            }
          },
          select: { id: true }
        });
        protectedConvIds = reviewerConvs.map((c) => c.id);
      }
    }

    // 1. Reset Status Pengguna ke ACTIVE (jika diminta)
    if (dto.resetUserAccountStatuses) {
      const updated = await this.prisma.user.updateMany({
        where: { status: { not: 'ACTIVE' } },
        data: { status: 'ACTIVE', suspendedAt: null, suspendedReason: null }
      });
      results.userAccountStatusesReset = updated.count;
    }

    // 2. Reset Status Pengguna / Stories
    if (dto.resetUserStatuses || dto.wipeAllUsers) {
      const preserveProtectedStories = dto.wipeAllUsers && !dto.resetUserStatuses && protectedUserIds.length > 0;
      if (preserveProtectedStories) {
        const deletedViews = await this.prisma.statusStoryView.deleteMany({
          where: {
            OR: [
              { viewerId: { notIn: protectedUserIds } },
              { story: { userId: { notIn: protectedUserIds } } }
            ]
          }
        });
        const deletedStories = await this.prisma.userStatusStory.deleteMany({
          where: { userId: { notIn: protectedUserIds } }
        });
        results.userStatusesReset = {
          views: deletedViews.count,
          stories: deletedStories.count
        };
      } else {
        const deletedViews = await this.prisma.statusStoryView.deleteMany({});
        const deletedStories = await this.prisma.userStatusStory.deleteMany({});
        results.userStatusesReset = {
          views: deletedViews.count,
          stories: deletedStories.count
        };
      }
    }

    // 3. Reset Riwayat Panggilan (Calls)
    if (dto.resetCalls || dto.wipeAllUsers) {
      const preserveProtectedCalls = dto.wipeAllUsers && !dto.resetCalls && protectedUserIds.length > 0;
      if (preserveProtectedCalls) {
        const deletedParticipants = await this.prisma.callParticipant.deleteMany({
          where: { userId: { notIn: protectedUserIds } }
        });
        const deletedCalls = await this.prisma.call.deleteMany({
          where: {
            OR: [
              { initiatorId: { notIn: protectedUserIds } },
              { participants: { none: {} } }
            ]
          }
        });
        results.callsReset = {
          participants: deletedParticipants.count,
          calls: deletedCalls.count
        };
      } else {
        const deletedParticipants = await this.prisma.callParticipant.deleteMany({});
        const deletedCalls = await this.prisma.call.deleteMany({});
        results.callsReset = {
          participants: deletedParticipants.count,
          calls: deletedCalls.count
        };
      }
    }

    // 4. Reset Direct Chats (Personal)
    if (dto.resetChats || dto.wipeAllUsers) {
      const directWhere: any = { type: 'PERSONAL' };
      if (dto.wipeAllUsers && !dto.resetChats && protectedConvIds.length > 0) {
        directWhere.id = { notIn: protectedConvIds };
      }
      const directConvs = await this.prisma.conversation.findMany({
        where: directWhere,
        select: { id: true }
      });
      const directIds = directConvs.map((c) => c.id);
      if (directIds.length > 0) {
        const msgs = await this.prisma.message.findMany({
          where: { conversationId: { in: directIds } },
          select: { id: true }
        });
        const msgIds = msgs.map((m) => m.id);
        if (msgIds.length > 0) {
          await this.prisma.messageReaction.deleteMany({ where: { messageId: { in: msgIds } } });
          await this.prisma.messageDelivery.deleteMany({ where: { messageId: { in: msgIds } } });
          await this.prisma.attachment.deleteMany({ where: { messageId: { in: msgIds } } });
          await this.prisma.message.deleteMany({ where: { id: { in: msgIds } } });
        }
        await this.prisma.conversationEvent.deleteMany({ where: { conversationId: { in: directIds } } });
        const grants = await this.prisma.conversationAccessGrant.findMany({
          where: { conversationId: { in: directIds } },
          select: { id: true }
        });
        const grantIds = grants.map((g) => g.id);
        if (grantIds.length > 0) {
          await this.prisma.conversationAccessApproval.deleteMany({ where: { grantId: { in: grantIds } } });
          await this.prisma.conversationAccessGrant.deleteMany({ where: { id: { in: grantIds } } });
        }
        await this.prisma.conversationMember.deleteMany({ where: { conversationId: { in: directIds } } });
        const delConvs = await this.prisma.conversation.deleteMany({ where: { id: { in: directIds } } });
        results.directChatsReset = {
          conversations: delConvs.count,
          messages: msgIds.length
        };
      } else {
        results.directChatsReset = { conversations: 0, messages: 0 };
      }
    }

    // 5. Reset Groups (Grup Obrolan)
    if (dto.resetGroups || dto.wipeAllUsers) {
      const groupConvs = await this.prisma.conversation.findMany({
        where: { type: 'GROUP' },
        select: { id: true }
      });
      const groupIds = groupConvs.map((c) => c.id);
      if (groupIds.length > 0) {
        const msgs = await this.prisma.message.findMany({
          where: { conversationId: { in: groupIds } },
          select: { id: true }
        });
        const msgIds = msgs.map((m) => m.id);
        if (msgIds.length > 0) {
          await this.prisma.messageReaction.deleteMany({ where: { messageId: { in: msgIds } } });
          await this.prisma.messageDelivery.deleteMany({ where: { messageId: { in: msgIds } } });
          await this.prisma.attachment.deleteMany({ where: { messageId: { in: msgIds } } });
          await this.prisma.message.deleteMany({ where: { id: { in: msgIds } } });
        }
        await this.prisma.conversationEvent.deleteMany({ where: { conversationId: { in: groupIds } } });
        const grants = await this.prisma.conversationAccessGrant.findMany({
          where: { conversationId: { in: groupIds } },
          select: { id: true }
        });
        const grantIds = grants.map((g) => g.id);
        if (grantIds.length > 0) {
          await this.prisma.conversationAccessApproval.deleteMany({ where: { grantId: { in: grantIds } } });
          await this.prisma.conversationAccessGrant.deleteMany({ where: { id: { in: grantIds } } });
        }
        await this.prisma.conversationMember.deleteMany({ where: { conversationId: { in: groupIds } } });
        const delConvs = await this.prisma.conversation.deleteMany({ where: { id: { in: groupIds } } });
        results.groupsReset = {
          conversations: delConvs.count,
          messages: msgIds.length
        };
      } else {
        results.groupsReset = { conversations: 0, messages: 0 };
      }
    }

    // 6. Wipe All Users (Hapus seluruh pengguna non-terlindungi; akun Play Store Review tetap utuh)
    if (dto.wipeAllUsers) {
      const targetUsers = await this.prisma.user.findMany({
        where: protectedUserIds.length > 0 ? { id: { notIn: protectedUserIds } } : {},
        select: { id: true }
      });
      const targetUserIds = targetUsers.map((u) => u.id);

      const targetDevices = await this.prisma.device.findMany({
        where: protectedUserIds.length > 0 ? { userId: { notIn: protectedUserIds } } : {},
        select: { id: true, userId: true }
      });
      const targetDeviceIds = targetDevices.map((d) => d.id);

      // Pastikan seluruh percakapan non-protected sudah bersih
      const remainingConvs = await this.prisma.conversation.findMany({
        where: protectedConvIds.length > 0 ? { id: { notIn: protectedConvIds } } : {},
        select: { id: true }
      });
      const remainingConvIds = remainingConvs.map((c) => c.id);
      if (remainingConvIds.length > 0) {
        const remMsgs = await this.prisma.message.findMany({
          where: { conversationId: { in: remainingConvIds } },
          select: { id: true }
        });
        const remMsgIds = remMsgs.map((m) => m.id);
        if (remMsgIds.length > 0) {
          await this.prisma.messageReaction.deleteMany({ where: { messageId: { in: remMsgIds } } });
          await this.prisma.messageDelivery.deleteMany({ where: { messageId: { in: remMsgIds } } });
          await this.prisma.attachment.deleteMany({ where: { messageId: { in: remMsgIds } } });
          await this.prisma.message.deleteMany({ where: { id: { in: remMsgIds } } });
        }
        await this.prisma.conversationEvent.deleteMany({ where: { conversationId: { in: remainingConvIds } } });
        const remGrants = await this.prisma.conversationAccessGrant.findMany({
          where: { conversationId: { in: remainingConvIds } },
          select: { id: true }
        });
        const remGrantIds = remGrants.map((g) => g.id);
        if (remGrantIds.length > 0) {
          await this.prisma.conversationAccessApproval.deleteMany({ where: { grantId: { in: remGrantIds } } });
          await this.prisma.conversationAccessGrant.deleteMany({ where: { id: { in: remGrantIds } } });
        }
        await this.prisma.conversationMember.deleteMany({ where: { conversationId: { in: remainingConvIds } } });
        await this.prisma.conversation.deleteMany({ where: { id: { in: remainingConvIds } } });
      }

      let delDevicesCount = 0;
      let delUsersCount = 0;

      if (targetUserIds.length > 0 || targetDeviceIds.length > 0) {
        // Bersihkan sisa pesan/reaction/delivery milik target user/device (jika ada)
        if (targetUserIds.length > 0) {
          await this.prisma.messageReaction.deleteMany({ where: { userId: { in: targetUserIds } } });
        }
        if (targetDeviceIds.length > 0) {
          await this.prisma.messageDelivery.deleteMany({ where: { deviceId: { in: targetDeviceIds } } });
        }
        const strayMsgs = await this.prisma.message.findMany({
          where: {
            OR: [
              ...(targetUserIds.length > 0 ? [{ senderUserId: { in: targetUserIds } }] : []),
              ...(targetDeviceIds.length > 0 ? [{ senderDeviceId: { in: targetDeviceIds } }] : [])
            ]
          },
          select: { id: true }
        });
        const strayMsgIds = strayMsgs.map((m) => m.id);
        if (strayMsgIds.length > 0) {
          await this.prisma.messageReaction.deleteMany({ where: { messageId: { in: strayMsgIds } } });
          await this.prisma.messageDelivery.deleteMany({ where: { messageId: { in: strayMsgIds } } });
          await this.prisma.attachment.deleteMany({ where: { messageId: { in: strayMsgIds } } });
          await this.prisma.message.deleteMany({ where: { id: { in: strayMsgIds } } });
        }

        // Bersihkan data user lainnya (hanya milik user non-protected)
        if (targetUserIds.length > 0) {
          await this.prisma.conversationMember.deleteMany({ where: { userId: { in: targetUserIds } } });
          await this.prisma.location.deleteMany({ where: { userId: { in: targetUserIds } } });
          await this.prisma.userReport.deleteMany({
            where: {
              OR: [
                { reporterId: { in: targetUserIds } },
                { reportedUserId: { in: targetUserIds } }
              ]
            }
          });
          await this.prisma.supportTicket.deleteMany({ where: { userId: { in: targetUserIds } } });
          await this.prisma.incidentTarget.deleteMany({ where: { userId: { in: targetUserIds } } });
        }

        await this.prisma.securityEvent.deleteMany({
          where: {
            OR: [
              ...(targetUserIds.length > 0 ? [{ userId: { in: targetUserIds } }] : []),
              ...(targetDeviceIds.length > 0 ? [{ deviceId: { in: targetDeviceIds } }] : [])
            ]
          }
        });
        await this.prisma.outboxEvent.deleteMany({});

        if (targetDeviceIds.length > 0) {
          await this.prisma.pushDevice.deleteMany({ where: { deviceId: { in: targetDeviceIds } } });
          await this.prisma.deviceKey.deleteMany({ where: { deviceId: { in: targetDeviceIds } } });
          await this.prisma.preKey.deleteMany({ where: { deviceId: { in: targetDeviceIds } } });
        }

        await this.prisma.deviceMigration.deleteMany({
          where: {
            OR: [
              ...(targetUserIds.length > 0 ? [{ identityId: { in: targetUserIds } }] : []),
              ...(targetDeviceIds.length > 0
                ? [
                    { sourceDeviceId: { in: targetDeviceIds } },
                    { targetDeviceId: { in: targetDeviceIds } }
                  ]
                : [])
            ]
          }
        });
        await this.prisma.deviceTransferRequest.deleteMany({
          where: {
            OR: [
              ...(targetUserIds.length > 0 ? [{ userId: { in: targetUserIds } }] : []),
              ...(targetDeviceIds.length > 0 ? [{ sourceDeviceId: { in: targetDeviceIds } }] : [])
            ]
          }
        });
        await this.prisma.session.deleteMany({
          where: {
            OR: [
              ...(targetUserIds.length > 0 ? [{ userId: { in: targetUserIds } }] : []),
              ...(targetDeviceIds.length > 0 ? [{ deviceId: { in: targetDeviceIds } }] : [])
            ]
          }
        });

        if (targetDeviceIds.length > 0) {
          const delDevices = await this.prisma.device.deleteMany({ where: { id: { in: targetDeviceIds } } });
          delDevicesCount = delDevices.count;
        }
        await this.prisma.otpCode.deleteMany({});
        if (targetUserIds.length > 0) {
          const delUsers = await this.prisma.user.deleteMany({ where: { id: { in: targetUserIds } } });
          delUsersCount = delUsers.count;
        }

        // Bersihkan cache Redis auth & presence milik user yang dihapus agar token lama langsung ditolak
        if (targetUserIds.length > 0 && typeof this.redisService?.del === 'function') {
          const redisKeys = [
            ...targetUserIds.flatMap((uid) => [
              `auth:ok:${uid}:nodev`,
              `user:${uid}:online`,
              `user:${uid}:avatar`
            ]),
            ...targetDevices.map((d) => `auth:ok:${d.userId}:${d.id}`)
          ];
          await Promise.allSettled(redisKeys.map((k) => this.redisService!.del(k)));
        }
      }

      results.usersWiped = {
        users: delUsersCount,
        devices: delDevicesCount,
        protectedUsersKept: protectedUsers.map((u) => u.username)
      };
    }

    // 7. Delete Wallpapers (HANYA jika secara eksplisit dicentang)
    if (dto.deleteWallpapers) {
      const delWp = await this.prisma.chatWallpaper.deleteMany({});
      results.wallpapersDeleted = delWp.count;
    }

    // 8. Delete Stickers (HANYA jika secara eksplisit dicentang)
    if (dto.deleteStickers) {
      const delItems = await this.prisma.stickerItem.deleteMany({});
      const delPacks = await this.prisma.stickerPack.deleteMany({});
      results.stickersDeleted = {
        items: delItems.count,
        packs: delPacks.count
      };
    }

    // 9. Reseed Defaults (Roles, Permissions, Super Admin, Default Wallpaper jika belum ada, Default Sticker jika belum ada)
    if (dto.reseedDefaults) {
      const reseedResult = await this.reseedDefaults();
      results.reseeded = reseedResult;
    }

    // Catat Audit Event
    try {
      await this.prisma.adminAuditEvent.create({
        data: {
          adminId,
          action: 'MAINTENANCE_RESET_EXECUTE',
          resource: 'maintenance',
          details: JSON.stringify({
            optionsRequested: {
              resetChats: !!dto.resetChats,
              resetGroups: !!dto.resetGroups,
              resetUserStatuses: !!dto.resetUserStatuses,
              resetCalls: !!dto.resetCalls,
              resetUserAccountStatuses: !!dto.resetUserAccountStatuses,
              wipeAllUsers: !!dto.wipeAllUsers,
              reseedDefaults: !!dto.reseedDefaults,
              deleteWallpapers: !!dto.deleteWallpapers,
              deleteStickers: !!dto.deleteStickers
            },
            summary: results
          }),
          ipAddress: ipAddress || 'internal'
        }
      });
    } catch (err) {
      console.error('Failed to log maintenance audit event:', err);
    }

    return {
      success: true,
      message: 'Operasi pemeliharaan dan reset data berhasil dijalankan.',
      results
    };
  }
}

