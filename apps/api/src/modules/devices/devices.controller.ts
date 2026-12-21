import { Controller, Get, Post, Body, Param, UseGuards, Req, Res, OnModuleDestroy } from '@nestjs/common';
import { Request, Response } from 'express';
import { DevicesService } from './devices.service';
import {
  RegisterDeviceDto,
  DeviceChallengeRequestDto,
  DeviceVerifyChallengeDto,
  UpdatePushTokenDto
} from './dto/devices.dto';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';

@Controller('devices')
export class DevicesController implements OnModuleDestroy {
  private static readonly MAX_SSE_STREAMS_PER_USER = 5;
  private readonly userSseStreams = new Map<string, Set<Response>>();

  constructor(private readonly devicesService: DevicesService) {}

  onModuleDestroy() {
    for (const streams of this.userSseStreams.values()) {
      for (const res of Array.from(streams)) {
        try {
          res.end();
        } catch (_) {}
      }
    }
    this.userSseStreams.clear();
  }

  /**
   * Request cryptographic authentication challenge nonce (Public)
   */
  @Post('challenge')
  challenge(@Body() dto?: DeviceChallengeRequestDto) {
    return this.devicesService.createChallenge(dto);
  }

  /**
   * Submit signed challenge to authenticate device and receive JWT session (Public)
   */
  @Post('verify')
  verify(@Body() dto: DeviceVerifyChallengeDto) {
    return this.devicesService.verifyChallenge(dto);
  }

  @Post()
  @UseGuards(JwtAuthGuard)
  register(
    @CurrentUser('userId') userId: string,
    @Body() dto: RegisterDeviceDto
  ) {
    return this.devicesService.registerDevice(userId, dto);
  }

  @Post('push-token')
  @UseGuards(JwtAuthGuard)
  updatePushToken(
    @CurrentUser('userId') userId: string,
    @Body() dto: UpdatePushTokenDto
  ) {
    return this.devicesService.updatePushToken(userId, dto);
  }

  @Post('test-push')
  @UseGuards(JwtAuthGuard)
  testPush(@CurrentUser('userId') userId: string) {
    return this.devicesService.testPushNotification(userId);
  }

  @Get('gotify-config')
  @UseGuards(JwtAuthGuard)
  gotifyConfig() {
    return this.devicesService.getGotifyConfig();
  }

  @Get('push-stream')
  @UseGuards(JwtAuthGuard)
  async pushStream(
    @CurrentUser('userId') userId: string,
    @Req() req: Request,
    @Res() res: Response
  ) {
    // Disable idle socket timeout on long-lived SSE connections
    req.socket?.setTimeout(0);

    // Enforce per-user concurrent SSE cap to prevent zombie socket buildup
    let streams = this.userSseStreams.get(userId);
    if (!streams) {
      streams = new Set<Response>();
      this.userSseStreams.set(userId, streams);
    }
    while (streams.size >= DevicesController.MAX_SSE_STREAMS_PER_USER) {
      const oldest = streams.values().next().value;
      if (!oldest) break;
      streams.delete(oldest);
      try {
        oldest.end();
      } catch (_) {}
    }
    streams.add(res);

    res.setHeader('Content-Type', 'text/event-stream');
    res.setHeader('Cache-Control', 'no-cache, no-transform');
    res.setHeader('Connection', 'keep-alive');
    res.setHeader('X-Accel-Buffering', 'no');
    res.flushHeaders?.();

    let closed = false;
    let heartbeat: NodeJS.Timeout | undefined;
    let unsubUser: (() => void) | undefined;
    let unsubGlobal: (() => void) | undefined;

    const cleanup = () => {
      if (closed) return;
      closed = true;
      if (heartbeat) {
        clearInterval(heartbeat);
        heartbeat = undefined;
      }
      const userSet = this.userSseStreams.get(userId);
      if (userSet) {
        userSet.delete(res);
        if (userSet.size === 0) {
          this.userSseStreams.delete(userId);
        }
      }
      try { unsubUser?.(); } catch (_) {}
      try { unsubGlobal?.(); } catch (_) {}
      unsubUser = undefined;
      unsubGlobal = undefined;
      if (!res.writableEnded) {
        try { res.end(); } catch (_) {}
      }
    };

    const safeWrite = (chunk: string): boolean => {
      if (closed || res.writableEnded || res.destroyed) {
        cleanup();
        return false;
      }
      try {
        res.write(chunk);
        return true;
      } catch (_) {
        cleanup();
        return false;
      }
    };

    // Register close/error handlers BEFORE any async subscribe so early disconnects never leak listeners
    req.on('close', cleanup);
    res.on('close', cleanup);
    res.on('error', cleanup);

    if (!safeWrite(`data: ${JSON.stringify({ type: 'CONNECTED', userId, timestamp: Date.now() })}\n\n`)) {
      return;
    }

    const channel = `user:${userId}`;
    const globalChannel = 'announcements:global';
    const redisService = this.devicesService.getRedisService();

    const onPushMessage = (msg: string) => {
      safeWrite(`data: ${msg}\n\n`);
    };

    if (redisService && !closed) {
      try {
        unsubUser = await redisService.subscribe(channel, onPushMessage);
        if (closed) {
          try { unsubUser?.(); } catch (_) {}
          unsubUser = undefined;
          return;
        }
        unsubGlobal = await redisService.subscribe(globalChannel, onPushMessage);
        if (closed) {
          try { unsubUser?.(); } catch (_) {}
          try { unsubGlobal?.(); } catch (_) {}
          unsubUser = undefined;
          unsubGlobal = undefined;
          return;
        }
      } catch (_) {
        // Non-fatal subscription error
      }
    }

    if (closed) return;

    // Replay any active ringing call, missed calls, or unread messages missed while offline/in Doze
    const sinceParam = req.query?.since ? Number(req.query.since) : undefined;
    this.devicesService
      .getPendingPushEvents(userId, sinceParam)
      .then((pendingEvents) => {
        if (!closed && Array.isArray(pendingEvents)) {
          for (const ev of pendingEvents) {
            if (!safeWrite(`data: ${JSON.stringify(ev)}\n\n`)) break;
          }
        }
      })
      .catch(() => {});

    // Backward-compatible SSE heartbeat interval:
    // Older mobile builds default to 25s (65s readTimeout); battery-optimized builds pass ?hb=55 (clamped 25..90s).
    const requestedHbSec = req.query?.hb ? Number(req.query.hb) : 25;
    const heartbeatMs =
      Number.isFinite(requestedHbSec)
        ? Math.min(90, Math.max(25, Math.round(requestedHbSec))) * 1000
        : 25_000;

    heartbeat = setInterval(() => {
      safeWrite(`: heartbeat ${Date.now()}\n\n`);
    }, heartbeatMs);
    if (typeof (heartbeat as any).unref === 'function') {
      (heartbeat as any).unref();
    }
  }

  @Get()
  @UseGuards(JwtAuthGuard)
  list(@CurrentUser('userId') userId: string) {
    return this.devicesService.listDevices(userId);
  }

  @Post('link/approve')
  @UseGuards(JwtAuthGuard)
  approveLinkedDevice(
    @CurrentUser('userId') userId: string,
    @Body() body: { qrPayload: string; deviceName?: string; platform?: string }
  ) {
    return this.devicesService.approveLinkedDeviceQr(userId, body);
  }

  @Post(':id/revoke')
  @UseGuards(JwtAuthGuard)
  revoke(
    @CurrentUser('userId') userId: string,
    @Param('id') deviceId: string
  ) {
    return this.devicesService.revokeDevice(userId, deviceId);
  }
}

