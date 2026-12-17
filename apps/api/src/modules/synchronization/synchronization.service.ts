import { Injectable, ForbiddenException } from '@nestjs/common';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';

@Injectable()
export class SynchronizationService {
  constructor(private readonly prisma: PrismaService) {}

  async syncConversation(userId: string, conversationId: string, cursor?: number, limit = 50) {
    const member = await this.prisma.conversationMember.findFirst({
      where: { conversationId, userId, leftAt: null }
    });
    if (!member) {
      throw new ForbiddenException('Not a member of this conversation');
    }

    const safeLimit = Number.isFinite(limit) ? Math.min(Math.max(1, Math.floor(limit)), 100) : 50;
    const where: any = { conversationId };
    if (cursor !== undefined && Number.isFinite(cursor)) {
      where.sequence = { gt: cursor };
    }

    const events = await this.prisma.conversationEvent.findMany({
      where,
      orderBy: { sequence: 'asc' },
      take: safeLimit
    });

    const lastEvent = events[events.length - 1];
    const nextCursor = lastEvent ? lastEvent.sequence : cursor || 0;
    const hasMore = events.length === safeLimit;

    return {
      conversationId,
      events: events.map((e) => {
        let parsedPayload: any = null;
        try {
          parsedPayload = JSON.parse(e.payload);
        } catch {
          parsedPayload = { raw: e.payload };
        }
        return {
          id: e.id,
          eventType: e.eventType,
          payload: parsedPayload,
          sequence: e.sequence,
          createdAt: e.createdAt
        };
      }),
      nextCursor,
      hasMore
    };
  }
}
