import { Injectable, NotFoundException, ForbiddenException, Logger } from '@nestjs/common';
import * as fs from 'fs';
import * as path from 'path';
import * as crypto from 'crypto';
import { Request, Response } from 'express';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { SeaweedFsService } from '../../infrastructure/seaweedfs/seaweedfs.service';
import { pipeStreamSafely } from '../../common/utils/safe-stream';

const AVATAR_DIR = process.env.AVATAR_DIR || path.join(process.cwd(), 'uploads', 'avatars');
const CHAT_MEDIA_DIR = process.env.CHAT_MEDIA_DIR || path.join(process.cwd(), 'uploads', 'chat-media');

const MIME_BY_EXT: Record<string, string> = {
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  png: 'image/png',
  webp: 'image/webp',
  gif: 'image/gif',
  heic: 'image/heic',
  mp4: 'video/mp4',
  mov: 'video/quicktime',
  webm: 'video/webm',
  mkv: 'video/x-matroska',
  '3gp': 'video/3gpp',
  m4a: 'audio/mp4',
  mp3: 'audio/mpeg',
  wav: 'audio/wav',
  ogg: 'audio/ogg',
  aac: 'audio/aac',
  flac: 'audio/flac',
  pdf: 'application/pdf',
  doc: 'application/msword',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  txt: 'text/plain; charset=utf-8',
  csv: 'text/csv; charset=utf-8',
  zip: 'application/zip',
  rar: 'application/vnd.rar',
  '7z': 'application/x-7z-compressed',
};

@Injectable()
export class AttachmentsService {
  private readonly logger = new Logger(AttachmentsService.name);

  constructor(
    private readonly prisma: PrismaService,
    private readonly seaweedFs: SeaweedFsService
  ) {}

  async uploadEncryptedAttachment(
    userId: string,
    messageId: string,
    fileBuffer: Buffer,
    mimeType: string,
    checksum: string
  ) {
    const message = await this.prisma.message.findUnique({
      where: { id: messageId },
      select: { id: true, senderUserId: true }
    });
    if (!message) {
      throw new NotFoundException('Message not found');
    }
    if (message.senderUserId !== userId) {
      throw new ForbiddenException('Not authorized to attach files to this message');
    }

    const blobId = `enc-${Date.now()}-${crypto.randomBytes(8).toString('hex')}`;
    await this.seaweedFs.uploadBlob(blobId, fileBuffer, 'application/octet-stream');

    const attachment = await this.prisma.attachment.create({
      data: {
        messageId,
        blobId,
        mimeType,
        fileSize: BigInt(fileBuffer.length),
        checksum
      }
    });

    return {
      id: attachment.id,
      blobId: attachment.blobId,
      mimeType: attachment.mimeType,
      fileSize: attachment.fileSize.toString(),
      checksum: attachment.checksum
    };
  }

  async getEncryptedBlob(blobId: string) {
    const blob = await this.seaweedFs.getBlob(blobId);
    if (!blob) {
      throw new NotFoundException('Encrypted attachment blob not found');
    }
    return blob;
  }

  async streamEncryptedBlob(userId: string, blobId: string, req: Request, res: Response): Promise<boolean> {
    const safeBlobId = path.basename(blobId);
    if (!safeBlobId || safeBlobId.includes('..')) {
      return false;
    }

    const attachment = await this.prisma.attachment.findFirst({
      where: { blobId: safeBlobId },
      select: {
        id: true,
        message: { select: { conversationId: true } }
      }
    });
    if (!attachment?.message?.conversationId) {
      return false;
    }

    const member = await this.prisma.conversationMember.findFirst({
      where: {
        conversationId: attachment.message.conversationId,
        userId,
        leftAt: null
      },
      select: { id: true }
    });
    if (!member) {
      throw new ForbiddenException('Not authorized to access this attachment');
    }

    if (this.seaweedFs) {
      return this.seaweedFs.streamBlob(safeBlobId, req, res, 'application/octet-stream');
    }
    return false;
  }

  /**
   * Uploads chat media (image/video/audio/document) from a temporary file path
   * by streaming directly into SeaweedFS with constant RAM usage.
   */
  async uploadChatMediaFromFile(
    tempFilePath: string,
    originalFilename: string,
    mimeType?: string,
    fileSize?: number
  ) {
    const rawExt = originalFilename?.split('.').pop()?.toLowerCase() || '';
    const cleanExt = rawExt.replace(/[^a-zA-Z0-9]/g, '') || this.extFromMime(mimeType) || 'bin';
    const blobId = `chat-${Date.now()}-${crypto.randomBytes(8).toString('hex')}.${cleanExt}`;
    // Only allow safe allowlisted MIME types; force application/octet-stream for active/unknown formats (prevents SVG/HTML XSS)
    const normalizedClientMime = (mimeType || '').toLowerCase().split(';')[0].trim();
    const isAllowlistedClientMime = Object.values(MIME_BY_EXT).some(
      (allowed) => allowed.split(';')[0].trim() === normalizedClientMime
    );
    const resolvedMime =
      MIME_BY_EXT[cleanExt] ||
      (isAllowlistedClientMime ? mimeType! : 'application/octet-stream');

    const stat = await fs.promises.stat(tempFilePath);
    const actualSize = typeof fileSize === 'number' && fileSize > 0 ? fileSize : stat.size;

    let seaweedUploaded = false;
    if (this.seaweedFs) {
      try {
        const readStream = fs.createReadStream(tempFilePath);
        await this.seaweedFs.uploadStream(blobId, readStream, resolvedMime, actualSize);
        seaweedUploaded = true;
      } catch (err: any) {
        this.logger.warn(`SeaweedFS stream upload failed for ${blobId}: ${err.message}`);
      }
    }

    // Only keep a local disk copy if SeaweedFS is unavailable (avoid double disk writes)
    if (!seaweedUploaded) {
      await fs.promises.mkdir(CHAT_MEDIA_DIR, { recursive: true });
      const localFilePath = path.join(CHAT_MEDIA_DIR, blobId);
      await fs.promises.copyFile(tempFilePath, localFilePath);
    }

    return {
      url: `/attachments/media/${blobId}`,
      blobId,
      mimeType: resolvedMime,
      filename: originalFilename || blobId,
      size: actualSize,
      storage: seaweedUploaded ? 'seaweedfs' : 'local',
    };
  }

  async streamChatMedia(blobId: string, req: Request, res: Response): Promise<boolean> {
    const safeBlobId = path.basename(blobId);
    if (!safeBlobId || safeBlobId.includes('..')) {
      return false;
    }

    const ext = safeBlobId.split('.').pop()?.toLowerCase() || '';
    const mime = MIME_BY_EXT[ext] || 'application/octet-stream';

    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Content-Security-Policy', "default-src 'none'; sandbox");
    res.setHeader('Cache-Control', 'public, max-age=604800, immutable');
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');

    if (this.seaweedFs) {
      const streamed = await this.seaweedFs.streamBlob(safeBlobId, req, res, mime);
      if (streamed) return true;
    }

    const candidateDirs = [
      CHAT_MEDIA_DIR,
      '/app/uploads/chat-media',
      '/app/apps/api/uploads/chat-media',
      path.join(process.cwd(), 'uploads', 'chat-media'),
    ].filter(Boolean) as string[];

    for (const dir of candidateDirs) {
      const localFilePath = path.join(dir, safeBlobId);
      let stat: fs.Stats | null = null;
      try {
        stat = await fs.promises.stat(localFilePath);
      } catch {
        stat = null;
      }
      if (stat && stat.isFile()) {
        const fileSize = stat.size;
        const range = req.headers.range;

        res.setHeader('Accept-Ranges', 'bytes');

        if (range) {
          const parts = range.replace(/bytes=/, '').split('-');
          const start = parseInt(parts[0], 10);
          const end = parts[1] ? parseInt(parts[1], 10) : fileSize - 1;
          if (isNaN(start) || isNaN(end) || start >= fileSize || end >= fileSize || start > end) {
            res.setHeader('Content-Range', `bytes */${fileSize}`);
            res.status(416).end();
            return true;
          }
          res.writeHead(206, {
            'Content-Range': `bytes ${start}-${end}/${fileSize}`,
            'Accept-Ranges': 'bytes',
            'Content-Length': end - start + 1,
            'Content-Type': mime,
            'Cache-Control': 'public, max-age=604800, immutable',
            'Access-Control-Allow-Origin': '*',
            'Cross-Origin-Resource-Policy': 'cross-origin',
          });
          pipeStreamSafely(fs.createReadStream(localFilePath, { start, end }), res, this.logger, safeBlobId);
          return true;
        }

        res.setHeader('Content-Type', mime);
        res.setHeader('Content-Length', fileSize);
        pipeStreamSafely(fs.createReadStream(localFilePath), res, this.logger, safeBlobId);
        return true;
      }
    }

    return false;
  }

  private extFromMime(mime?: string): string | null {
    if (!mime) return null;
    const clean = mime.toLowerCase().split(';')[0].trim();
    for (const [ext, m] of Object.entries(MIME_BY_EXT)) {
      if (m.split(';')[0].trim() === clean) return ext;
    }
    return null;
  }

  async uploadAvatar(fileBuffer: Buffer, mimeType: string = 'image/jpeg', filename?: string) {
    const rawExt = filename?.split('.').pop()?.toLowerCase() || 'jpg';
    const cleanExt = rawExt.replace(/[^a-zA-Z0-9]/g, '') || 'jpg';
    const blobId = `avatar-${Date.now()}-${crypto.randomBytes(8).toString('hex')}.${cleanExt}`;

    const safeAvatarMime =
      cleanExt === 'png'
        ? 'image/png'
        : cleanExt === 'webp'
          ? 'image/webp'
          : cleanExt === 'gif'
            ? 'image/gif'
            : 'image/jpeg';

    let seaweedUploaded = false;
    if (this.seaweedFs) {
      try {
        await this.seaweedFs.uploadBlob(blobId, fileBuffer, safeAvatarMime);
        seaweedUploaded = true;
      } catch (err: any) {
        this.logger.warn(`SeaweedFS upload avatar skipped/failed: ${err.message}`);
      }
    }

    try {
      await fs.promises.mkdir(AVATAR_DIR, { recursive: true });
      const localFilePath = path.join(AVATAR_DIR, blobId);
      await fs.promises.writeFile(localFilePath, fileBuffer);
    } catch (fsErr: any) {
      this.logger.warn(`Local disk avatar backup skipped: ${fsErr.message}`);
    }

    return {
      url: `/attachments/avatar/${blobId}`,
      blobId,
      mimeType: safeAvatarMime,
      size: fileBuffer.length
    };
  }

  async streamAvatar(blobId: string, req: Request, res: Response): Promise<boolean> {
    const safeBlobId = path.basename(blobId);
    const ext = safeBlobId.split('.').pop()?.toLowerCase() || 'jpg';
    let mime = 'image/jpeg';
    if (ext === 'png') mime = 'image/png';
    else if (ext === 'webp') mime = 'image/webp';
    else if (ext === 'gif') mime = 'image/gif';

    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Content-Security-Policy', "default-src 'none'; sandbox");
    res.setHeader('Cache-Control', 'public, max-age=86400');
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');

    if (this.seaweedFs) {
      const streamed = await this.seaweedFs.streamBlob(safeBlobId, req, res, mime);
      if (streamed) return true;
    }

    const candidateDirs = [
      AVATAR_DIR,
      '/app/uploads/avatars',
      '/app/apps/api/uploads/avatars',
      path.join(process.cwd(), 'uploads', 'avatars'),
    ].filter(Boolean) as string[];

    for (const dir of candidateDirs) {
      const localFilePath = path.join(dir, safeBlobId);
      try {
        await fs.promises.access(localFilePath, fs.constants.F_OK);
      } catch {
        continue;
      }
      res.setHeader('Content-Type', mime);
      pipeStreamSafely(fs.createReadStream(localFilePath), res, this.logger, safeBlobId);
      return true;
    }

    return false;
  }
}
