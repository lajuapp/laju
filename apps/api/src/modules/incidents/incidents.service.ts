import { Injectable, NotFoundException } from '@nestjs/common';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { CreateIncidentDto } from './dto/incident.dto';

@Injectable()
export class IncidentsService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService
  ) {}

  async createIncident(dto: CreateIncidentDto) {
    return this.prisma.$transaction(async (tx) => {
      const incident = await tx.incident.create({
        data: {
          title: dto.title,
          description: dto.description,
          severity: dto.severity || 'MEDIUM',
          status: 'OPEN'
        }
      });

      if (dto.targetUserId || dto.targetDeviceId) {
        await tx.incidentTarget.create({
          data: {
            incidentId: incident.id,
            userId: dto.targetUserId,
            deviceId: dto.targetDeviceId,
            isContained: false
          }
        });
      }

      return incident;
    });
  }

  async listIncidents() {
    return this.prisma.incident.findMany({
      include: {
        targets: {
          include: {
            user: { select: { id: true, username: true } }
          }
        }
      },
      orderBy: { createdAt: 'desc' },
      take: 200
    });
  }

  async containIncident(incidentId: string, wipeApplicationData: boolean = false) {
    const incident = await this.prisma.incident.findUnique({
      where: { id: incidentId },
      include: { targets: true }
    });

    if (!incident) {
      throw new NotFoundException('Incident not found');
    }

    const authKeysToInvalidate = new Set<string>();
    const containmentNotices: Array<{ userId: string; deviceId?: string | null }> = [];

    const result = await this.prisma.$transaction(async (tx) => {
      await tx.incident.update({
        where: { id: incidentId },
        data: {
          status: 'CONTAINED',
          containedAt: new Date()
        }
      });

      for (const target of incident.targets) {
        await tx.incidentTarget.update({
          where: { id: target.id },
          data: { isContained: true, containedAt: new Date() }
        });

        if (target.deviceId) {
          const updatedDevice = await tx.device.update({
            where: { id: target.deviceId },
            data: { status: 'CONTAINED' },
            select: { id: true, userId: true }
          });
          await tx.session.deleteMany({
            where: { deviceId: target.deviceId }
          });

          const ownerUserId = target.userId || updatedDevice.userId;
          if (ownerUserId) {
            authKeysToInvalidate.add(`auth:ok:${ownerUserId}:${target.deviceId}`);
            authKeysToInvalidate.add(`auth:ok:${ownerUserId}:nodev`);
            containmentNotices.push({ userId: ownerUserId, deviceId: target.deviceId });
          }
        }

        if (target.userId && !target.deviceId) {
          await tx.user.update({
            where: { id: target.userId },
            data: { status: 'SUSPENDED' }
          });
          await tx.session.deleteMany({
            where: { userId: target.userId }
          });
          const userDevices = await tx.device.findMany({
            where: { userId: target.userId },
            select: { id: true }
          });
          authKeysToInvalidate.add(`auth:ok:${target.userId}:nodev`);
          for (const d of userDevices) {
            authKeysToInvalidate.add(`auth:ok:${target.userId}:${d.id}`);
          }
          containmentNotices.push({ userId: target.userId, deviceId: null });
        }
      }

      return { success: true, message: 'Incident targets contained' };
    });

    // Execute Redis cache invalidation & real-time push AFTER DB transaction commits
    if (authKeysToInvalidate.size > 0 && typeof this.redis?.del === 'function') {
      await Promise.allSettled(
        Array.from(authKeysToInvalidate).map((key) => this.redis.del(key))
      );
    }

    if (containmentNotices.length > 0 && typeof this.redis?.publish === 'function') {
      const nowMs = Date.now();
      await Promise.allSettled(
        containmentNotices.map(({ userId, deviceId }) =>
          this.redis.publish(
            `user:${userId}`,
            JSON.stringify({
              type: 'CONTAINMENT_ORDER',
              incidentId,
              deviceId: deviceId || undefined,
              wipeApplicationData,
              reason: 'Perangkat atau akun ditangguhkan oleh prosedur keamanan.',
              timestamp: nowMs
            })
          )
        )
      );
    }

    return result;
  }

  async restoreIncident(incidentId: string) {
    const incident = await this.prisma.incident.findUnique({
      where: { id: incidentId },
      include: { targets: true }
    });

    if (!incident) {
      throw new NotFoundException('Incident not found');
    }

    return this.prisma.$transaction(async (tx) => {
      await tx.incident.update({
        where: { id: incidentId },
        data: { status: 'RESOLVED', resolvedAt: new Date() }
      });

      for (const target of incident.targets) {
        await tx.incidentTarget.update({
          where: { id: target.id },
          data: { isContained: false }
        });

        if (target.deviceId) {
          await tx.device.update({
            where: { id: target.deviceId },
            data: { status: 'ACTIVE' }
          });
        }

        if (target.userId) {
          await tx.user.update({
            where: { id: target.userId },
            data: { status: 'ACTIVE' }
          });
        }
      }

      return { success: true, message: 'Incident resolved and targets restored' };
    });
  }
}
