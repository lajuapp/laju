import {
  Controller,
  Get,
  Post,
  Delete,
  Param,
  Body,
  UseGuards,
  UseInterceptors,
  UploadedFile,
  Req,
  Res
} from '@nestjs/common';
import { FileInterceptor } from '@nestjs/platform-express';
import { Request, Response } from 'express';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as crypto from 'crypto';
import { diskStorage } from 'multer';
import { StatusService } from './status.service';
import { CreateStatusDto, ReactStatusDto } from './dto/status.dto';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';

const statusTmpStorage = diskStorage({
  destination: (_req, _file, cb) => cb(null, os.tmpdir()),
  filename: (_req, file, cb) => {
    const ext = path.extname(file.originalname || '').replace(/[^a-zA-Z0-9.]/g, '');
    cb(null, `laju-st-${Date.now()}-${crypto.randomBytes(6).toString('hex')}${ext}`);
  },
});

@Controller('status')
export class StatusController {
  constructor(private readonly statusService: StatusService) {}

  @Post('upload')
  @UseGuards(JwtAuthGuard)
  @UseInterceptors(
    FileInterceptor('file', {
      storage: statusTmpStorage,
      limits: { fileSize: 150 * 1024 * 1024 },
    })
  )
  async uploadStatusMedia(
    @CurrentUser('userId') userId: string,
    @UploadedFile() file?: Express.Multer.File,
    @Body() body?: { filename?: string; mimeType?: string; base64Data?: string }
  ) {
    if (file?.path) {
      try {
        return await this.statusService.uploadMediaFromFile(
          userId,
          file.path,
          body?.filename || file.originalname || 'status.mp4',
          body?.mimeType || file.mimetype || 'video/mp4',
          file.size
        );
      } finally {
        fs.promises.unlink(file.path).catch(() => {});
      }
    }
    return this.statusService.uploadMedia(userId, {
      filename: body?.filename || 'status.jpg',
      mimeType: body?.mimeType || 'image/jpeg',
      base64Data: body?.base64Data || '',
    });
  }

  @Get('media/:blobId')
  getStatusMedia(
    @Param('blobId') blobId: string,
    @Req() req: Request,
    @Res() res: Response
  ) {
    return this.statusService.streamStatusMedia(blobId, req, res);
  }

  @Post()
  @UseGuards(JwtAuthGuard)
  createStatus(
    @CurrentUser('userId') userId: string,
    @Body() dto: CreateStatusDto
  ) {
    return this.statusService.createStatus(userId, dto);
  }

  @Get('me')
  @UseGuards(JwtAuthGuard)
  getMyStatuses(@CurrentUser('userId') userId: string) {
    return this.statusService.getMyStatuses(userId);
  }

  @Get('contacts')
  @UseGuards(JwtAuthGuard)
  getContactsStatuses(@CurrentUser('userId') userId: string) {
    return this.statusService.getContactsStatuses(userId);
  }

  @Get('muted')
  @UseGuards(JwtAuthGuard)
  getMutedStatusContacts(@CurrentUser('userId') userId: string) {
    return this.statusService.getMutedStatusContacts(userId);
  }

  @Post('muted/:targetUserId')
  @UseGuards(JwtAuthGuard)
  muteStatusContact(
    @CurrentUser('userId') userId: string,
    @Param('targetUserId') targetUserId: string
  ) {
    return this.statusService.muteStatusContact(userId, targetUserId);
  }

  @Delete('muted/:targetUserId')
  @UseGuards(JwtAuthGuard)
  unmuteStatusContact(
    @CurrentUser('userId') userId: string,
    @Param('targetUserId') targetUserId: string
  ) {
    return this.statusService.unmuteStatusContact(userId, targetUserId);
  }

  @Get('official')
  @UseGuards(JwtAuthGuard)
  getOfficialStatuses(@CurrentUser('userId') userId: string) {
    return this.statusService.getOfficialStatuses(userId);
  }

  @Post('official/:id/view')
  @UseGuards(JwtAuthGuard)
  markOfficialStatusViewed(
    @CurrentUser('userId') userId: string,
    @Param('id') announcementId: string
  ) {
    return this.statusService.markOfficialStatusViewed(userId, announcementId);
  }

  @Get(':id/views')
  @UseGuards(JwtAuthGuard)
  getStatusViewers(
    @CurrentUser('userId') userId: string,
    @Param('id') storyId: string
  ) {
    return this.statusService.getStatusViewers(userId, storyId);
  }

  @Post(':id/view')
  @UseGuards(JwtAuthGuard)
  markStatusViewed(
    @CurrentUser('userId') userId: string,
    @Param('id') storyId: string
  ) {
    return this.statusService.markStatusViewed(userId, storyId);
  }

  @Post(':id/react')
  @UseGuards(JwtAuthGuard)
  reactToStatus(
    @CurrentUser('userId') userId: string,
    @Param('id') storyId: string,
    @Body() dto: ReactStatusDto
  ) {
    return this.statusService.reactToStatus(userId, storyId, dto.emoji);
  }

  @Delete(':id')
  @UseGuards(JwtAuthGuard)
  deleteStatus(
    @CurrentUser('userId') userId: string,
    @Param('id') storyId: string
  ) {
    return this.statusService.deleteStatus(userId, storyId);
  }
}
