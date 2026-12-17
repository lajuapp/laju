import { Injectable, NotFoundException, ForbiddenException, BadRequestException, Optional, Logger, HttpStatus, InternalServerErrorException, OnModuleInit, OnModuleDestroy } from '@nestjs/common';
import { Request, Response } from 'express';
import * as fs from 'fs';
import * as path from 'path';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { SeaweedFsService } from '../../infrastructure/seaweedfs/seaweedfs.service';
import { pipeStreamSafely } from '../../common/utils/safe-stream';
import { CreateStatusDto, StatusTypeDto } from './dto/status.dto';

const STATUS_MEDIA_DIR = process.env.STATUS_MEDIA_DIR || path.join(process.cwd(), 'uploads', 'status-media');

@Injectable()
export class StatusService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(StatusService.name);
  private cleanupInterval?: NodeJS.Timeout;
  private isCleaningExpired = false;

  constructor(
    private readonly prisma: PrismaService,
    private readonly redis: RedisService,
    @Optional() private readonly seaweedFs?: SeaweedFsService
  ) {}

  onModuleInit() {
    this.cleanupExpiredStatuses().catch((err) => {
      this.logger.error(`Error in startup status cleanup: ${err.message}`);
    });
    this.cleanupInterval = setInterval(() => {
      this.cleanupExpiredStatuses().catch((err) => {
        this.logger.error(`Error in periodic status cleanup: ${err.message}`);
      });
    }, 15 * 60 * 1000); // Check every 15 minutes
    if (typeof (this.cleanupInterval as any).unref === 'function') {
      (this.cleanupInterval as any).unref();
    }
  }

  onModuleDestroy() {
    if (this.cleanupInterval) {
      clearInterval(this.cleanupInterval);
    }
  }

  private extractBlobId(urlOrPath?: string | null): string | null {
    if (!urlOrPath) return null;
    const match = urlOrPath.match(/(?:asset-|status-|enc-|laju-)[a-zA-Z0-9_.-]+/);
    return match ? match[0] : null;
  }

  async cleanupExpiredStatuses(): Promise<number> {
    if (this.isCleaningExpired) return 0;
    this.isCleaningExpired = true;

    try {
      const now = new Date();
      const expired = await this.prisma.userStatusStory.findMany({
        where: {
          expiresAt: { lte: now }
        },
        select: {
          id: true,
          type: true,
          content: true
        },
        take: 200
      });

      if (expired.length === 0) return 0;

      let mediaCleaned = 0;
      const BATCH_SIZE = 10;
      for (let i = 0; i < expired.length; i += BATCH_SIZE) {
        const batch = expired.slice(i, i + BATCH_SIZE);
        await Promise.allSettled(
          batch.map(async (story) => {
            const blobId = this.extractBlobId(story.content);
            if (!blobId) return;
            if (this.seaweedFs) {
              try {
                await this.seaweedFs.deleteBlob(blobId);
                mediaCleaned++;
              } catch (_) {}
            }
            const localPath = path.join(STATUS_MEDIA_DIR, blobId);
            await fs.promises.unlink(localPath).catch(() => {});
          })
        );
      }

      const storyIds = expired.map((s) => s.id);
      await this.prisma.statusStoryView.deleteMany({
        where: { storyId: { in: storyIds } }
      }).catch(() => {});
      await this.prisma.userStatusStory.deleteMany({
        where: { id: { in: storyIds } }
      }).catch(() => {});

      this.logger.log(`Pembersihan otomatis: menghapus ${expired.length} status kedaluwarsa & ${mediaCleaned} berkas media SeaweedFS.`);
      return expired.length;
    } finally {
      this.isCleaningExpired = false;
    }
  }

  private async fileExistsAsync(filePath: string): Promise<boolean> {
    try {
      await fs.promises.access(filePath, fs.constants.F_OK);
      return true;
    } catch {
      return false;
    }
  }

  private async assertCanAccessStory(viewerId: string, ownerId: string): Promise<void> {
    if (viewerId === ownerId) return;
    const shared = await this.prisma.conversationMember.findFirst({
      where: {
        userId: viewerId,
        leftAt: null,
        conversation: {
          members: {
            some: { userId: ownerId, leftAt: null }
          }
        }
      },
      select: { id: true }
    });
    if (!shared) {
      throw new ForbiddenException('You do not have permission to interact with this status');
    }
  }

  private async broadcastStatusUpdate(ownerId: string, payloadObj: Record<string, any>) {
    try {
      const myConversations = await this.prisma.conversationMember.findMany({
        where: { userId: ownerId, leftAt: null },
        select: { conversationId: true },
        take: 200
      });
      const convIds = myConversations.map((c) => c.conversationId);
      const contactMembers = convIds.length > 0
        ? await this.prisma.conversationMember.findMany({
            where: {
              conversationId: { in: convIds },
              userId: { not: ownerId },
              leftAt: null
            },
            select: { userId: true },
            distinct: ['userId'],
            take: 500
          })
        : [];

      const publisher = this.redis.getClient();
      if (!publisher) return;

      const payload = JSON.stringify(payloadObj);
      const targetIds = [ownerId, ...contactMembers.map((m) => m.userId)];

      if (typeof publisher.pipeline === 'function') {
        const CHUNK = 100;
        for (let i = 0; i < targetIds.length; i += CHUNK) {
          const pipe = publisher.pipeline();
          for (const uid of targetIds.slice(i, i + CHUNK)) {
            pipe.publish(`user:${uid}`, payload);
          }
          await pipe.exec().catch(() => {});
        }
      } else {
        await Promise.allSettled(
          targetIds.map((uid) => publisher.publish(`user:${uid}`, payload))
        );
      }
    } catch (_) {}
  }

  async createStatus(userId: string, dto: CreateStatusDto) {
    const expiresAt = new Date(Date.now() + 24 * 60 * 60 * 1000); // 24 hours expiry
    const created = await (this.prisma.userStatusStory as any).create({
      data: {
        userId,
        type: dto.type || StatusTypeDto.TEXT,
        content: dto.content,
        caption: dto.caption,
        backgroundColor: dto.backgroundColor,
        fontStyle: dto.fontStyle,
        privacyMode: dto.privacyMode || 'contacts',
        allowedUserIds: dto.allowedUserIds ?? [],
        excludedUserIds: dto.excludedUserIds ?? [],
        expiresAt
      },
      include: {
        user: {
          select: {
            id: true,
            username: true
          }
        },
        views: true
      }
    });

    // Broadcast STATUS_UPDATE in real-time to active contacts & sender's devices (pipelined)
    await this.broadcastStatusUpdate(userId, {
      type: 'STATUS_UPDATE',
      userId,
      username: created.user?.username,
      statusId: created.id,
      action: 'CREATED',
      createdAt: created.createdAt
    });

    return created;
  }

  async getMyStatuses(userId: string) {
    const now = new Date();
    const stories = await this.prisma.userStatusStory.findMany({
      where: {
        userId,
        expiresAt: { gt: now }
      },
      orderBy: { createdAt: 'asc' },
      take: 50,
      include: {
        views: {
          orderBy: { viewedAt: 'desc' },
          take: 200,
          include: {
            viewer: {
              select: {
                id: true,
                username: true,
                phoneNumber: true
              }
            }
          }
        }
      }
    });

    // Enrich views with avatars using a single batched Redis MGET
    const viewerIds = Array.from(
      new Set(stories.flatMap((s) => s.views.map((v) => v.viewerId)))
    );
    const avatarMap = new Map<string, string | null>();
    if (viewerIds.length > 0) {
      const avatarVals = await this.redis.mget(viewerIds.map((id) => `user:${id}:avatar`)).catch(() => []);
      viewerIds.forEach((id, idx) => avatarMap.set(id, avatarVals[idx] ?? null));
    }

    return stories.map((story) => ({
      ...story,
      views: story.views.map((v) => ({
        ...v,
        viewer: {
          ...v.viewer,
          avatarUrl: avatarMap.get(v.viewerId) ?? null
        }
      }))
    }));
  }

  async getContactsStatuses(userId: string) {
    const now = new Date();

    // 1. Get contacts: users who share any conversation with current user
    const myConversations = await this.prisma.conversationMember.findMany({
      where: { userId, leftAt: null },
      select: { conversationId: true }
    });
    const convIds = myConversations.map((c) => c.conversationId);

    const [contactMembers, blockedRows, mutedRows] = await Promise.all([
      this.prisma.conversationMember.findMany({
        where: {
          conversationId: { in: convIds },
          userId: { not: userId },
          leftAt: null
        },
        select: { userId: true },
        distinct: ['userId']
      }),
      (this.prisma as any).blockedUser.findMany({
        where: {
          OR: [{ blockerId: userId }, { blockedId: userId }]
        },
        select: { blockerId: true, blockedId: true }
      }).catch(() => []),
      (this.prisma as any).statusMutedContact.findMany({
        where: { userId },
        select: { mutedUserId: true }
      }).catch(() => []),
    ]);

    const blockedSet = new Set<string>();
    for (const row of blockedRows) {
      blockedSet.add(row.blockerId === userId ? row.blockedId : row.blockerId);
    }
    const mutedSet = new Set<string>(mutedRows.map((r: any) => r.mutedUserId));

    const contactUserIds = contactMembers
      .map((m) => m.userId)
      .filter((id) => !blockedSet.has(id));

    // Zero-Knowledge Privacy: never expose statuses of random strangers when user has no contacts yet
    if (contactUserIds.length === 0) {
      return [];
    }

    // 2. Fetch all active stories from those contacts (bounded)
    const allStories: any[] = await this.prisma.userStatusStory.findMany({
      where: {
        userId: { in: contactUserIds },
        expiresAt: { gt: now }
      },
      orderBy: { createdAt: 'asc' },
      take: 250,
      include: {
        user: {
          select: {
            id: true,
            username: true,
            phoneNumber: true
          }
        },
        views: {
          where: { viewerId: userId }
        }
      }
    });

    // Enforce per-story privacy settings (contacts / contacts_except / only_share)
    const stories = allStories.filter((story) => {
      const mode = (story.privacyMode || 'contacts').toLowerCase();
      if (mode === 'only_share') {
        const allowed: string[] = Array.isArray(story.allowedUserIds) ? story.allowedUserIds : [];
        return allowed.includes(userId);
      }
      if (mode === 'contacts_except') {
        const excluded: string[] = Array.isArray(story.excludedUserIds) ? story.excludedUserIds : [];
        return !excluded.includes(userId);
      }
      return true;
    });

    // 3. Group stories by user with single batched Redis MGET for avatars
    const uniqueStoryUserIds = Array.from(new Set(stories.map((s) => s.userId)));
    const avatarMap = new Map<string, string | null>();
    if (uniqueStoryUserIds.length > 0) {
      const avatarVals = await this.redis
        .mget(uniqueStoryUserIds.map((id) => `user:${id}:avatar`))
        .catch(() => []);
      uniqueStoryUserIds.forEach((id, idx) => avatarMap.set(id, avatarVals[idx] ?? null));
    }

    const userStoryMap = new Map<string, any>();
    for (const story of stories) {
      if (!userStoryMap.has(story.userId)) {
        userStoryMap.set(story.userId, {
          userId: story.userId,
          username: story.user.username,
          phoneNumber: story.user.phoneNumber,
          avatarUrl: avatarMap.get(story.userId) ?? null,
          isMuted: mutedSet.has(story.userId),
          stories: []
        });
      }
      userStoryMap.get(story.userId).stories.push(story);
    }

    return Array.from(userStoryMap.values());
  }

  async getMutedStatusContacts(userId: string) {
    const rows = await (this.prisma as any).statusMutedContact.findMany({
      where: { userId },
      select: { mutedUserId: true, createdAt: true }
    });
    return {
      mutedUserIds: rows.map((r: any) => r.mutedUserId)
    };
  }

  async muteStatusContact(userId: string, targetUserId: string) {
    if (userId === targetUserId) {
      throw new BadRequestException('Cannot mute your own status');
    }
    await (this.prisma as any).statusMutedContact.upsert({
      where: { userId_mutedUserId: { userId, mutedUserId: targetUserId } },
      update: {},
      create: { userId, mutedUserId: targetUserId }
    });
    return { success: true, mutedUserId: targetUserId };
  }

  async unmuteStatusContact(userId: string, targetUserId: string) {
    await (this.prisma as any).statusMutedContact.deleteMany({
      where: { userId, mutedUserId: targetUserId }
    });
    return { success: true, unmutedUserId: targetUserId };
  }

  async markStatusViewed(userId: string, storyId: string) {
    const story = await this.prisma.userStatusStory.findUnique({
      where: { id: storyId }
    });
    if (!story || story.expiresAt <= new Date()) {
      throw new NotFoundException('Story not found');
    }
    await this.assertCanAccessStory(userId, story.userId);

    return this.prisma.statusStoryView.upsert({
      where: {
        storyId_viewerId: {
          storyId,
          viewerId: userId
        }
      },
      update: {
        viewedAt: new Date()
      },
      create: {
        storyId,
        viewerId: userId
      }
    });
  }

  async getStatusViewers(userId: string, storyId: string) {
    const story = await this.prisma.userStatusStory.findUnique({
      where: { id: storyId }
    });
    if (!story) {
      throw new NotFoundException('Story not found');
    }
    if (story.userId !== userId) {
      throw new ForbiddenException('Cannot view viewers of another user story');
    }

    const views = await this.prisma.statusStoryView.findMany({
      where: { storyId },
      orderBy: { viewedAt: 'desc' },
      take: 200,
      include: {
        viewer: {
          select: {
            id: true,
            username: true,
            phoneNumber: true
          }
        }
      }
    });

    const viewerIds = Array.from(new Set(views.map((v) => v.viewerId)));
    const avatarMap = new Map<string, string | null>();
    if (viewerIds.length > 0) {
      const avatarVals = await this.redis.mget(viewerIds.map((id) => `user:${id}:avatar`)).catch(() => []);
      viewerIds.forEach((id, idx) => avatarMap.set(id, avatarVals[idx] ?? null));
    }

    return views.map((v) => ({
      id: v.id,
      storyId: v.storyId,
      viewerId: v.viewerId,
      reaction: v.reaction,
      viewedAt: v.viewedAt,
      viewer: {
        ...v.viewer,
        avatarUrl: avatarMap.get(v.viewerId) ?? null
      }
    }));
  }

  async reactToStatus(userId: string, storyId: string, emoji: string) {
    const story = await this.prisma.userStatusStory.findUnique({
      where: { id: storyId }
    });
    if (!story || story.expiresAt <= new Date()) {
      throw new NotFoundException('Story not found');
    }
    await this.assertCanAccessStory(userId, story.userId);

    return this.prisma.statusStoryView.upsert({
      where: {
        storyId_viewerId: {
          storyId,
          viewerId: userId
        }
      },
      update: {
        reaction: emoji,
        viewedAt: new Date()
      },
      create: {
        storyId,
        viewerId: userId,
        reaction: emoji
      }
    });
  }

  async deleteStatus(userId: string, storyId: string) {
    const story = await this.prisma.userStatusStory.findUnique({
      where: { id: storyId }
    });
    if (!story) {
      throw new NotFoundException('Story not found');
    }
    if (story.userId !== userId) {
      throw new ForbiddenException('Cannot delete another user story');
    }

    const blobId = this.extractBlobId(story.content);
    if (blobId) {
      if (this.seaweedFs) {
        try {
          await this.seaweedFs.deleteBlob(blobId);
        } catch (_) {}
      }
      try {
        const localPath = path.join(STATUS_MEDIA_DIR, blobId);
        await fs.promises.unlink(localPath).catch(() => {});
      } catch (_) {}
    }

    await this.prisma.statusStoryView.deleteMany({
      where: { storyId }
    }).catch(() => {});

    await this.prisma.userStatusStory.delete({
      where: { id: storyId }
    });

    await this.broadcastStatusUpdate(story.userId, {
      type: 'STATUS_UPDATE',
      userId: story.userId,
      statusId: storyId,
      action: 'DELETED'
    });

    return { success: true };
  }

  async getOfficialStatuses(userId: string) {
    const announcements = await this.prisma.systemAnnouncement.findMany({
      where: { isActive: true },
      orderBy: { createdAt: 'asc' }
    });

    const now = new Date();
    const results: any[] = [];

    // Batch announcement meta & target lookups via a single Redis MGET + parallel sismember
    const metaAndTargetKeys = announcements.flatMap((a) => [
      `announcement:${a.id}:meta`,
      `announcement:${a.id}:target`,
    ]);
    const [kvVals, viewedFlags] = await Promise.all([
      this.redis && metaAndTargetKeys.length > 0
        ? this.redis.mget(metaAndTargetKeys).catch(() => [])
        : Promise.resolve([]),
      this.redis
        ? Promise.all(
            announcements.map((a) =>
              this.redis
                .getClient()
                .sismember(`announcement:${a.id}:views`, userId)
                .then((v) => v === 1)
                .catch(() => false)
            )
          )
        : Promise.resolve(announcements.map(() => false)),
    ]);

    for (let i = 0; i < announcements.length; i++) {
      const a = announcements[i];
      let meta: any = {};
      let target: any = { targetType: 'ALL' };
      const isViewed = viewedFlags[i] === true;

      const metaStr = kvVals[i * 2];
      if (metaStr) {
        try { meta = JSON.parse(metaStr); } catch (_) {}
      }
      const targetMeta = kvVals[i * 2 + 1];
      if (targetMeta) {
        try { target = JSON.parse(targetMeta); } catch (_) {}
      }

      // Check target audience
      if (target.targetType !== 'ALL') {
        if (!Array.isArray(target.targetUserIds) || !target.targetUserIds.includes(userId)) {
          continue; // not for this user
        }
      }

      // Check expiration
      if (meta.expiresAt) {
        const exp = new Date(meta.expiresAt);
        if (now > exp) {
          continue; // expired
        }
      }

      results.push({
        id: a.id,
        title: a.title,
        content: a.content,
        type: a.type,
        mediaType: meta.mediaType || 'TEXT',
        mediaUrl: meta.mediaUrl || null,
        backgroundColor: meta.backgroundColor || '#0F3E37',
        actionUrl: meta.actionUrl || null,
        actionTitle: meta.actionTitle || null,
        createdAt: a.createdAt,
        expiresAt: meta.expiresAt || null,
        isViewed
      });
    }

    return results;
  }

  async markOfficialStatusViewed(userId: string, announcementId: string) {
    if (this.redis) {
      try {
        await this.redis.getClient().sadd(`announcement:${announcementId}:views`, userId);
      } catch (_) {}
    }
    return { success: true };
  }

  async uploadMediaFromFile(
    _userId: string,
    tempFilePath: string,
    filename: string,
    mimeType: string,
    fileSize?: number
  ) {
    const defaultExt = mimeType?.startsWith('image/') ? 'jpg' : 'mp4';
    const rawExt = filename?.split('.').pop()?.toLowerCase() || defaultExt;
    const cleanExt = rawExt.replace(/[^a-zA-Z0-9]/g, '') || defaultExt;
    const blobId = `status-${crypto.randomBytes(12).toString('hex')}.${cleanExt}`;
    const contentType = mimeType || (cleanExt === 'mp4' ? 'video/mp4' : 'image/jpeg');

    const stat = await fs.promises.stat(tempFilePath);
    const actualSize = typeof fileSize === 'number' && fileSize > 0 ? fileSize : stat.size;

    let seaweedUploaded = false;
    if (this.seaweedFs) {
      try {
        const readStream = fs.createReadStream(tempFilePath);
        await this.seaweedFs.uploadStream(blobId, readStream, contentType, actualSize);
        seaweedUploaded = true;
      } catch (swErr: any) {
        this.logger.error(`Failed to stream status media to SeaweedFS: ${swErr.message}`);
      }
    }

    // Only write local fallback copy if SeaweedFS failed (avoid double disk writes)
    if (!seaweedUploaded) {
      await fs.promises.mkdir(STATUS_MEDIA_DIR, { recursive: true });
      const localFilePath = path.join(STATUS_MEDIA_DIR, blobId);
      await fs.promises.copyFile(tempFilePath, localFilePath);
    }

    return {
      url: `/status/media/${blobId}`,
      blobId,
      filename,
      size: actualSize
    };
  }

  async uploadMedia(
    userId: string,
    body: { filename: string; mimeType: string; base64Data: string }
  ) {
    if (!body?.base64Data) {
      throw new BadRequestException('base64Data is required');
    }

    const rawData = body.base64Data.includes(',')
      ? body.base64Data.split(',')[1]
      : body.base64Data;
    const buffer = Buffer.from(rawData, 'base64');
    const defaultExt = body.mimeType?.startsWith('image/') ? 'jpg' : 'mp4';
    const rawExt = body.filename?.split('.').pop()?.toLowerCase() || defaultExt;
    const cleanExt = rawExt.replace(/[^a-zA-Z0-9]/g, '') || defaultExt;
    const blobId = `status-${crypto.randomBytes(12).toString('hex')}.${cleanExt}`;
    const contentType = body.mimeType || (cleanExt === 'mp4' ? 'video/mp4' : 'image/jpeg');

    // 1. Primary: Persist directly to SeaweedFS Object Storage
    let seaweedUploaded = false;
    if (this.seaweedFs) {
      try {
        await this.seaweedFs.uploadBlob(blobId, buffer, contentType);
        seaweedUploaded = true;
      } catch (swErr: any) {
        this.logger.error(`Failed to upload status media to SeaweedFS: ${swErr.message}`);
      }
    }

    // 2. Fallback to local disk ONLY if SeaweedFS failed (avoid double disk writes)
    if (!seaweedUploaded) {
      try {
        await fs.promises.mkdir(STATUS_MEDIA_DIR, { recursive: true });
        const localFilePath = path.join(STATUS_MEDIA_DIR, blobId);
        await fs.promises.writeFile(localFilePath, buffer);
      } catch (fsErr: any) {
        this.logger.warn(`Notice: Local status disk fallback failed: ${fsErr.message}`);
      }
    }

    if (!seaweedUploaded && !(await this.fileExistsAsync(path.join(STATUS_MEDIA_DIR, blobId)))) {
      throw new InternalServerErrorException('Gagal menyimpan berkas media status');
    }

    return {
      url: `/status/media/${blobId}`,
      blobId,
      filename: body.filename,
      size: buffer.length
    };
  }

  async streamStatusMedia(blobId: string, req: Request, res: Response) {
    const safeBlobId = path.basename(blobId);
    if (!safeBlobId || safeBlobId.includes('..')) {
      return res.status(HttpStatus.BAD_REQUEST).json({ error: 'Invalid blob ID' });
    }

    const ext = safeBlobId.split('.').pop()?.toLowerCase() || 'mp4';
    let mime = 'video/mp4';
    if (ext === 'jpg' || ext === 'jpeg') mime = 'image/jpeg';
    else if (ext === 'png') mime = 'image/png';
    else if (ext === 'webp') mime = 'image/webp';
    else if (ext === 'gif') mime = 'image/gif';
    else if (ext === 'mp4') mime = 'video/mp4';
    else if (ext === 'webm') mime = 'video/webm';
    else if (ext === 'mov') mime = 'video/quicktime';

    // 1. Primary: Stream directly from SeaweedFS Object Storage
    if (this.seaweedFs) {
      const streamed = await this.seaweedFs.streamBlob(safeBlobId, req, res, mime);
      if (streamed) return;
    }

    // 2. Fallback: Check local disk directories (legacy migration support)
    const candidateDirs = [
      STATUS_MEDIA_DIR,
      '/app/uploads/status-media',
      '/app/apps/api/uploads/status-media',
      path.join(process.cwd(), 'uploads', 'status-media'),
    ].filter(Boolean) as string[];

    for (const dir of candidateDirs) {
      const localFilePath = path.join(dir, safeBlobId);
      if (await this.fileExistsAsync(localFilePath)) {
        try {
          // Auto-migrate legacy file to SeaweedFS in background
          if (this.seaweedFs) {
            fs.promises.readFile(localFilePath)
              .then(buf => this.seaweedFs?.uploadBlob(safeBlobId, buf, mime))
              .catch(() => {});
          }

          const stat = await fs.promises.stat(localFilePath);
          const fileSize = stat.size;
          const range = req.headers.range;

          res.setHeader('Accept-Ranges', 'bytes');
          res.setHeader('Cache-Control', 'public, max-age=86400');
          res.setHeader('Access-Control-Allow-Origin', '*');
          res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');

          if (range) {
            const parts = range.replace(/bytes=/, '').split('-');
            const start = parseInt(parts[0], 10);
            const end = parts[1] ? parseInt(parts[1], 10) : fileSize - 1;

            if (start >= fileSize || end >= fileSize || start > end) {
              res.setHeader('Content-Range', `bytes */${fileSize}`);
              return res.status(HttpStatus.REQUESTED_RANGE_NOT_SATISFIABLE).end();
            }

            const chunksize = end - start + 1;
            const stream = fs.createReadStream(localFilePath, { start, end });
            res.writeHead(HttpStatus.PARTIAL_CONTENT, {
              'Content-Range': `bytes ${start}-${end}/${fileSize}`,
              'Accept-Ranges': 'bytes',
              'Content-Length': chunksize,
              'Content-Type': mime,
              'Access-Control-Allow-Origin': '*',
              'Cross-Origin-Resource-Policy': 'cross-origin',
            });
            pipeStreamSafely(stream, res, this.logger, safeBlobId);
            return;
          }

          res.setHeader('Content-Type', mime);
          res.setHeader('Content-Length', fileSize);
          const stream = fs.createReadStream(localFilePath);
          pipeStreamSafely(stream, res, this.logger, safeBlobId);
          return;
        } catch (err: any) {
          this.logger.error(`Error reading local status file: ${err.message}`);
        }
      }
    }

    return res.status(HttpStatus.NOT_FOUND).json({ error: 'Status media not found' });
  }
}

