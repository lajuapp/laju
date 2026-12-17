import {
  Injectable,
  NotFoundException,
  ConflictException,
  BadRequestException
} from '@nestjs/common';
import * as bcrypt from 'bcryptjs';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { UpdateUserProfileDto } from './dto/users.dto';
import { CreateUserReportDto, ReviewUserReportDto } from './dto/reports.dto';

@Injectable()
export class UsersService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService
  ) {}

  async getProfile(userId: string) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: {
        id: true,
        username: true,
        email: true,
        phoneNumber: true,
        status: true,
        trustScore: true,
        twoFactorEnabled: true,
        avatarUrl: true,
        e2eePublicKey: true,
        createdAt: true,
        updatedAt: true,
        devices: {
          where: { status: 'ACTIVE' },
          select: { id: true, deviceUuid: true, name: true, lastSeenAt: true }
        }
      }
    });

    if (!user) {
      throw new NotFoundException('User not found');
    }

    const [avatarUrl, about] = await Promise.all([
      this.redis.get(`user:${userId}:avatar`),
      this.redis.get(`user:${userId}:about`)
    ]);
    return { ...user, avatarUrl: avatarUrl || user.avatarUrl || null, about: about ?? 'Available' };
  }

  async updateProfile(userId: string, dto: UpdateUserProfileDto) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId }
    });

    if (!user) {
      throw new NotFoundException('User not found');
    }

    // Check unique conflicts if username is changing
    if (dto.username && dto.username !== user.username) {
      const existing = await this.prisma.user.findUnique({
        where: { username: dto.username }
      });
      if (existing) {
        throw new ConflictException('Username is already taken');
      }
    }

    // Check unique conflicts if email is changing
    if (dto.email && dto.email !== user.email) {
      const existing = await this.prisma.user.findUnique({
        where: { email: dto.email }
      });
      if (existing) {
        throw new ConflictException('Email address is already in use');
      }
    }

    // Check unique conflicts if phoneNumber is changing
    if (dto.phoneNumber && dto.phoneNumber !== user.phoneNumber) {
      const existing = await this.prisma.user.findUnique({
        where: { phoneNumber: dto.phoneNumber }
      });
      if (existing) {
        throw new ConflictException('Phone number is already in use');
      }
    }

    if (dto.avatarUrl !== undefined) {
      if (dto.avatarUrl && dto.avatarUrl.length > 0) {
        await this.redis.set(`user:${userId}:avatar`, dto.avatarUrl);
      } else {
        await this.redis.del(`user:${userId}:avatar`);
      }
    }

    if (dto.status !== undefined) {
      if (dto.status && dto.status.length > 0) {
        await this.redis.set(`user:${userId}:about`, dto.status);
      } else {
        await this.redis.del(`user:${userId}:about`);
      }
    }

    let hashedPin: string | undefined = undefined;
    if (dto.twoFactorPin !== undefined) {
      const pinStr = dto.twoFactorPin?.trim();
      if (pinStr && pinStr.length > 0) {
        if (pinStr.startsWith('$2a$') || pinStr.startsWith('$2b$')) {
          hashedPin = pinStr;
        } else {
          const salt = await bcrypt.genSalt(10);
          hashedPin = await bcrypt.hash(pinStr, salt);
        }
      }
    }

    const updated = await this.prisma.user.update({
      where: { id: userId },
      data: {
        username: dto.username,
        email: dto.email,
        phoneNumber: dto.phoneNumber,
        twoFactorEnabled: dto.twoFactorEnabled,
        ...(dto.avatarUrl !== undefined ? { avatarUrl: dto.avatarUrl && dto.avatarUrl.length > 0 ? dto.avatarUrl : null } : {}),
        ...(dto.e2eePublicKey !== undefined ? { e2eePublicKey: dto.e2eePublicKey?.trim() || null } : {}),
        ...(hashedPin !== undefined ? { twoFactorPin: hashedPin } : {})
      },
      select: {
        id: true,
        username: true,
        email: true,
        phoneNumber: true,
        status: true,
        twoFactorEnabled: true,
        avatarUrl: true,
        e2eePublicKey: true,
        createdAt: true,
        updatedAt: true
      }
    });

    const [avatarUrl, about] = await Promise.all([
      this.redis.get(`user:${userId}:avatar`),
      this.redis.get(`user:${userId}:about`)
    ]);
    return { ...updated, avatarUrl: avatarUrl || updated.avatarUrl || null, about: about ?? 'Available' };
  }

  private parseSafeLimit(limitStr?: string, defaultLimit = 50, maxLimit = 100): number {
    if (!limitStr) return defaultLimit;
    const parsed = parseInt(limitStr, 10);
    if (!Number.isFinite(parsed) || parsed <= 0) return defaultLimit;
    return Math.min(parsed, maxLimit);
  }

  private parseSafeOffset(offsetStr?: string): number {
    if (!offsetStr) return 0;
    const parsed = parseInt(offsetStr, 10);
    if (!Number.isFinite(parsed) || parsed < 0) return 0;
    return parsed;
  }

  private async invalidateAuthCacheForUser(userId: string) {
    if (!this.redis || typeof this.redis.del !== 'function') return;
    try {
      const devices = await this.prisma.device.findMany({
        where: { userId },
        select: { id: true }
      });
      const keys = [
        `auth:ok:${userId}:nodev`,
        `user:${userId}:online`,
        ...devices.map((d) => `auth:ok:${userId}:${d.id}`)
      ];
      await Promise.all(keys.map((k) => this.redis.del(k).catch(() => {})));
    } catch (_) {}
  }

  async searchUsers(currentUserId: string, query?: string, limitStr?: string, offsetStr?: string) {
    const limit = this.parseSafeLimit(limitStr, 50, 100);
    const offset = this.parseSafeOffset(offsetStr);
    const q = query?.trim();

    // Zero-Knowledge Privacy Policy:
    // Disallow public directory browsing. Search requires at least 3 characters.
    if (!q || q.length < 3) {
      return {
        users: [],
        total: 0,
        limit,
        offset
      };
    }

    const whereClause: any = {
      status: 'ACTIVE',
      id: { not: currentUserId },
      OR: [
        { username: { equals: q, mode: 'insensitive' } },
        { username: { startsWith: q, mode: 'insensitive' } }
      ]
    };

    const [users, total] = await Promise.all([
      this.prisma.user.findMany({
        where: whereClause,
        select: {
          id: true,
          username: true,
          status: true,
          avatarUrl: true,
          e2eePublicKey: true,
          createdAt: true
        },
        take: limit,
        skip: offset,
        orderBy: { username: 'asc' }
      }),
      this.prisma.user.count({ where: whereClause })
    ]);

    // Batch Redis avatar & online lookups in a single MGET instead of 2*N individual gets
    const keys = users.flatMap((u) => [`user:${u.id}:avatar`, `user:${u.id}:online`]);
    let redisVals: (string | null)[] = [];
    if (keys.length > 0 && this.redis) {
      try {
        if (typeof this.redis.mget === 'function') {
          redisVals = await this.redis.mget(keys);
        } else {
          redisVals = await Promise.all(keys.map((k) => this.redis.get(k).catch(() => null)));
        }
      } catch (_) {}
    }

    const usersWithAvatar = users.map((u, idx) => {
      const avatarUrl = redisVals[idx * 2] ?? null;
      const onlineRaw = redisVals[idx * 2 + 1] ?? null;
      return {
        ...u,
        avatarUrl: avatarUrl || u.avatarUrl || null,
        isOnline: onlineRaw === '1'
      };
    });

    return {
      users: usersWithAvatar,
      total,
      limit,
      offset
    };
  }

  async getUserById(userId: string) {
    let user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: {
        id: true,
        username: true,
        status: true,
        trustScore: true,
        avatarUrl: true,
        e2eePublicKey: true,
        createdAt: true
      }
    });

    if (!user) {
      user = await this.prisma.user.findUnique({
        where: { username: userId },
        select: {
          id: true,
          username: true,
          status: true,
          trustScore: true,
          avatarUrl: true,
          e2eePublicKey: true,
          createdAt: true
        }
      });
    }

    if (!user) {
      throw new NotFoundException('User not found');
    }

    const [avatarUrl, about, onlineRaw] = await Promise.all([
      this.redis.get(`user:${user.id}:avatar`),
      this.redis.get(`user:${user.id}:about`),
      this.redis.get(`user:${user.id}:online`),
    ]);
    return { ...user, avatarUrl: avatarUrl || user.avatarUrl || null, about: about ?? 'Available', isOnline: onlineRaw === '1' };
  }

  async createUserReport(reporterId: string, dto: CreateUserReportDto) {
    if (reporterId === dto.reportedUserId) {
      throw new BadRequestException('You cannot report your own account');
    }

    const reportedUser = await this.prisma.user.findUnique({
      where: { id: dto.reportedUserId }
    });

    if (!reportedUser) {
      throw new NotFoundException('Reported user not found');
    }

    const report = await (this.prisma as any).userReport.create({
      data: {
        reporterId,
        reportedUserId: dto.reportedUserId,
        category: dto.category,
        reason: dto.reason.trim(),
        // Always enforce safe server-side default deduction; moderators can adjust during review
        scoreDeduction: 10,
        status: 'PENDING'
      },
      include: {
        reporter: {
          select: { id: true, username: true }
        },
        reportedUser: {
          select: { id: true, username: true, trustScore: true }
        }
      }
    });

    return {
      success: true,
      message: 'Report submitted successfully. Moderation team will review your report.',
      report
    };
  }

  async getUserTrustScore(userId: string) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId },
      select: {
        id: true,
        username: true,
        trustScore: true,
        status: true
      }
    });

    if (!user) {
      throw new NotFoundException('User not found');
    }

    let level = 'EXCELLENT';
    if (user.trustScore < 30) {
      level = 'HIGH_RISK';
    } else if (user.trustScore < 60) {
      level = 'FAIR';
    } else if (user.trustScore < 85) {
      level = 'GOOD';
    }

    return {
      userId: user.id,
      username: user.username,
      trustScore: user.trustScore,
      reputationLevel: level,
      status: user.status
    };
  }

  async listReports(status?: string, limitStr?: string, offsetStr?: string) {
    const limit = this.parseSafeLimit(limitStr, 50, 100);
    const offset = this.parseSafeOffset(offsetStr);
    const whereClause: any = {};
    if (status) {
      whereClause.status = status.toUpperCase();
    }

    const [reports, total] = await Promise.all([
      (this.prisma as any).userReport.findMany({
        where: whereClause,
        include: {
          reporter: {
            select: { id: true, username: true }
          },
          reportedUser: {
            select: { id: true, username: true, trustScore: true, status: true }
          }
        },
        take: limit,
        skip: offset,
        orderBy: { createdAt: 'desc' }
      }),
      (this.prisma as any).userReport.count({ where: whereClause })
    ]);

    return {
      reports,
      total,
      limit,
      offset
    };
  }

  async reviewReport(reportId: string, reviewerId: string, dto: ReviewUserReportDto) {
    const report = await (this.prisma as any).userReport.findUnique({
      where: { id: reportId },
      include: {
        reportedUser: true
      }
    });

    if (!report) {
      throw new NotFoundException('Report not found');
    }

    if (report.status !== 'PENDING') {
      throw new BadRequestException(`Report has already been reviewed (Status: ${report.status})`);
    }

    if (dto.action === 'APPROVE') {
      const deduction = dto.scoreDeduction ?? report.scoreDeduction ?? 10;
      const currentScore = report.reportedUser.trustScore ?? 100;
      const newScore = Math.max(0, currentScore - deduction);
      const shouldSuspend = newScore <= 20;

      const updatedReport = await this.prisma.$transaction(async (tx) => {
        // Atomic conditional claim on PENDING status (prevents double trust-score deduction)
        const claimed = await (tx as any).userReport.updateMany({
          where: { id: reportId, status: 'PENDING' },
          data: {
            status: 'APPROVED',
            scoreDeduction: deduction,
            reviewNotes: dto.reviewNotes,
            reviewedAt: new Date(),
            reviewedBy: reviewerId
          }
        });
        if (claimed.count !== 1) {
          throw new BadRequestException('Report has already been reviewed');
        }

        const updateData: any = {
          trustScore: newScore
        };
        if (shouldSuspend) {
          updateData.status = 'SUSPENDED';
          updateData.suspendedReason = 'Skor kepercayaan akun terlalu rendah akibat pelanggaran berulang';
          updateData.suspendedAt = new Date();
        }

        await tx.user.update({
          where: { id: report.reportedUserId },
          data: updateData
        });

        if (shouldSuspend) {
          await tx.session.deleteMany({ where: { userId: report.reportedUserId } });
        }

        return (tx as any).userReport.findUnique({
          where: { id: reportId },
          include: {
            reportedUser: {
              select: { id: true, username: true, trustScore: true, status: true }
            }
          }
        });
      });

      if (shouldSuspend) {
        await this.invalidateAuthCacheForUser(report.reportedUserId);
      }

      return {
        success: true,
        message: `Report approved. User trust score deducted by ${deduction} points (New score: ${newScore}).`,
        report: updatedReport
      };
    } else {
      const claimed = await (this.prisma as any).userReport.updateMany({
        where: { id: reportId, status: 'PENDING' },
        data: {
          status: 'REJECTED',
          reviewNotes: dto.reviewNotes,
          reviewedAt: new Date(),
          reviewedBy: reviewerId
        }
      });
      if (claimed.count !== 1) {
        throw new BadRequestException('Report has already been reviewed');
      }

      const updatedReport = await (this.prisma as any).userReport.findUnique({
        where: { id: reportId },
        include: {
          reportedUser: {
            select: { id: true, username: true, trustScore: true, status: true }
          }
        }
      });

      return {
        success: true,
        message: 'Report rejected. No trust score was deducted.',
        report: updatedReport
      };
    }
  }

  async createSupportTicket(userId: string, data: { subject: string; message: string; category?: string; appVersion?: string }) {
    const ticketCode = `TKT-${Date.now().toString(36).toUpperCase()}-${Math.floor(1000 + Math.random() * 9000)}`;

    const ticket = await this.prisma.supportTicket.create({
      data: {
        ticketCode,
        userId,
        category: data.category || 'General',
        subject: data.subject,
        message: data.message,
        appVersion: data.appVersion || '1.0.0',
        status: 'OPEN',
        priority: 'MEDIUM',
      },
    });

    return {
      success: true,
      ticketId: ticket.id,
      ticketCode: ticket.ticketCode,
      message: 'Tiket bantuan berhasil dikirim. Tim dukungan kami akan segera meninjau.',
      createdAt: ticket.createdAt.toISOString(),
    };
  }

  async getUserTickets(userId: string) {
    const tickets = await this.prisma.supportTicket.findMany({
      where: { userId },
      orderBy: { createdAt: 'desc' },
      select: {
        id: true,
        ticketCode: true,
        category: true,
        subject: true,
        message: true,
        appVersion: true,
        status: true,
        priority: true,
        responseMessage: true,
        resolvedAt: true,
        createdAt: true,
        updatedAt: true,
      },
    });

    return {
      success: true,
      data: tickets,
      total: tickets.length,
    };
  }

  async deleteAccount(userId: string, reason?: string, ipAddress?: string) {
    const user = await this.prisma.user.findUnique({
      where: { id: userId }
    });

    if (!user) {
      throw new NotFoundException('User not found');
    }

    // 1. Audit log the deletion and reasoning before permanently removing records
    try {
      await this.prisma.adminAuditEvent.create({
        data: {
          adminId: 'SYSTEM',
          action: 'ACCOUNT_DELETED',
          resource: 'USER',
          resourceId: user.id,
          ipAddress: ipAddress || null,
          details: JSON.stringify({
            username: user.username,
            reason: reason || 'User requested deletion',
            deletedAt: new Date().toISOString()
          })
        }
      });
    } catch (_) {}

    // 2. Clean up Redis cached user & auth keys BEFORE deleting devices/user
    await this.invalidateAuthCacheForUser(userId);
    try {
      await Promise.all([
        this.redis.del(`user:${userId}:avatar`),
        this.redis.del(`user:${userId}:about`),
        this.redis.del(`user:${userId}:token`)
      ]);
    } catch (_) {}

    // 3. Cascade delete User record (deletes devices, sessions, keys, locations, memberships, etc.)
    await this.prisma.user.delete({
      where: { id: userId }
    });

    return {
      success: true,
      message: 'Account and associated records permanently deleted.'
    };
  }
}
