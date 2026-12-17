import {
  Controller,
  Post,
  Get,
  Param,
  Body,
  UseGuards,
  UseInterceptors,
  UploadedFile,
  Req,
  Res,
  HttpStatus,
  BadRequestException,
} from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import { Request, Response } from 'express';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as crypto from 'crypto';
import { diskStorage } from 'multer';
import { AttachmentsService } from './attachments.service';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';

const tmpUploadStorage = diskStorage({
  destination: (_req, _file, cb) => cb(null, os.tmpdir()),
  filename: (_req, file, cb) => {
    const ext = path.extname(file.originalname || '').replace(/[^a-zA-Z0-9.]/g, '');
    cb(null, `laju-up-${Date.now()}-${crypto.randomBytes(6).toString('hex')}${ext}`);
  },
});

@Controller('attachments')
export class AttachmentsController {
  constructor(private readonly attachmentsService: AttachmentsService) {}

  /**
   * Streaming multipart upload for chat media (images, videos, voice notes, documents).
   * Streams to temp disk -> SeaweedFS without holding large files in Node.js heap.
   */
  @Post('media')
  @UseGuards(JwtAuthGuard)
  @UseInterceptors(
    FileInterceptor('file', {
      storage: tmpUploadStorage,
      limits: { fileSize: 150 * 1024 * 1024 }, // 150 MB streaming limit
    })
  )
  async uploadChatMedia(
    @UploadedFile() file?: Express.Multer.File,
    @Body() body?: { filename?: string; mimeType?: string }
  ) {
    if (!file || !file.path) {
      throw new BadRequestException('File multipart "file" wajib disertakan');
    }

    try {
      const originalName = body?.filename || file.originalname || 'media.bin';
      const mimeType = body?.mimeType || file.mimetype || 'application/octet-stream';
      return await this.attachmentsService.uploadChatMediaFromFile(
        file.path,
        originalName,
        mimeType,
        file.size
      );
    } finally {
      fs.promises.unlink(file.path).catch(() => {});
    }
  }

  /**
   * Streams chat media directly from SeaweedFS with HTTP 206 Range support
   * for video scrubbing, audio playback, and image/document caching.
   */
  @Get('media/:blobId')
  async getChatMedia(
    @Param('blobId') blobId: string,
    @Req() req: Request,
    @Res() res: Response
  ) {
    const success = await this.attachmentsService.streamChatMedia(blobId, req, res);
    if (!success && !res.headersSent) {
      return res.status(HttpStatus.NOT_FOUND).json({ error: 'Media blob not found' });
    }
  }

  @Post('avatar')
  @UseGuards(JwtAuthGuard)
  @UseInterceptors(
    FileInterceptor('file', {
      storage: tmpUploadStorage,
      limits: { fileSize: 10 * 1024 * 1024 },
    })
  )
  async uploadAvatar(
    @UploadedFile() file?: Express.Multer.File,
    @Body() body?: { base64Data?: string; filename?: string; mimeType?: string }
  ) {
    if (file?.path) {
      try {
        const buffer = await fs.promises.readFile(file.path);
        if (buffer.length < 50) {
          throw new BadRequestException('Berkas avatar tidak valid atau terlalu kecil');
        }
        return await this.attachmentsService.uploadAvatar(
          buffer,
          body?.mimeType || file.mimetype || 'image/jpeg',
          body?.filename || file.originalname || 'avatar.jpg'
        );
      } finally {
        fs.promises.unlink(file.path).catch(() => {});
      }
    }

    if (!body?.base64Data) {
      throw new BadRequestException('File multipart "file" atau base64Data avatar wajib disertakan');
    }
    const rawData = body.base64Data.includes(',')
      ? body.base64Data.split(',')[1]
      : body.base64Data;
    const buffer = Buffer.from(rawData, 'base64');
    if (buffer.length < 50) {
      throw new BadRequestException('Berkas avatar tidak valid atau terlalu kecil');
    }
    return this.attachmentsService.uploadAvatar(
      buffer,
      body.mimeType || 'image/jpeg',
      body.filename || 'avatar.jpg'
    );
  }

  @Get('avatar/:blobId')
  async getAvatar(
    @Param('blobId') blobId: string,
    @Req() req: Request,
    @Res() res: Response
  ) {
    const success = await this.attachmentsService.streamAvatar(blobId, req, res);
    if (!success && !res.headersSent) {
      return res.status(HttpStatus.NOT_FOUND).json({ error: 'Avatar blob not found' });
    }
  }

  @Post(':messageId')
  @UseGuards(JwtAuthGuard)
  async upload(
    @CurrentUser('userId') userId: string,
    @Param('messageId') messageId: string,
    @Body() body: { base64Data: string; mimeType: string; checksum: string }
  ) {
    if (!body?.base64Data) {
      throw new BadRequestException('base64Data wajib disertakan');
    }
    const buffer = Buffer.from(body.base64Data, 'base64');
    return this.attachmentsService.uploadEncryptedAttachment(
      userId,
      messageId,
      buffer,
      body.mimeType || 'application/octet-stream',
      body.checksum
    );
  }

  @Get(':blobId')
  @UseGuards(JwtAuthGuard)
  async download(
    @CurrentUser('userId') userId: string,
    @Param('blobId') blobId: string,
    @Req() req: Request,
    @Res() res: Response
  ) {
    const streamed = await this.attachmentsService.streamEncryptedBlob(userId, blobId, req, res);
    if (!streamed && !res.headersSent) {
      return res.status(HttpStatus.NOT_FOUND).json({ error: 'Encrypted attachment blob not found' });
    }
  }
}
