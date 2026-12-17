import {
  WebSocketGateway,
  WebSocketServer,
  OnGatewayConnection,
  OnGatewayDisconnect,
  OnGatewayInit
} from '@nestjs/websockets';
import { Server, WebSocket } from 'ws';
import { Logger, OnModuleDestroy } from '@nestjs/common';
import { JwtService } from '@nestjs/jwt';
import { ConfigService } from '@nestjs/config';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';
import { MessagingService } from './messaging.service';
import { ConversationsService } from '../conversations/conversations.service';

interface ChatClient {
  ws: WebSocket;
  userId: string;
  deviceId: string;
  isAlive: boolean;
}

const MAX_WS_PAYLOAD_BYTES = 256 * 1024; // 256 KB cap per WS frame (media uses HTTP multipart)
const MAX_SOCKETS_PER_USER = 8;

@WebSocketGateway({
  path: '/ws/chat',
  maxPayload: MAX_WS_PAYLOAD_BYTES,
  cors: { origin: '*' }
})
export class ChatGateway implements OnGatewayConnection, OnGatewayDisconnect, OnGatewayInit, OnModuleDestroy {
  @WebSocketServer()
  server!: Server;

  private readonly logger = new Logger(ChatGateway.name);
  private clients = new Map<string, ChatClient>(); // socketId -> ChatClient
  private userSockets = new Map<string, Set<string>>(); // userId -> Set<socketId>
  private lastPresenceRefresh = new Map<string, number>(); // userId -> epoch ms
  private heartbeatInterval?: NodeJS.Timeout;

  private touchUserOnline(userId: string, force: boolean = false) {
    const now = Date.now();
    const last = this.lastPresenceRefresh.get(userId) || 0;
    if (force || now - last >= 30_000) {
      this.lastPresenceRefresh.set(userId, now);
      this.redisService.set(`user:${userId}:online`, '1', 'EX', 120).catch(() => {});
    }
  }

  constructor(
    private readonly jwtService: JwtService,
    private readonly configService: ConfigService,
    private readonly prisma: PrismaService,
    private readonly redisService: RedisService,
    private readonly messagingService: MessagingService,
    private readonly conversationsService: ConversationsService
  ) {}

  private async verifyWsSession(userId: string, deviceId: string): Promise<boolean> {
    const authCacheKey = `auth:ok:${userId}:${deviceId || 'nodev'}`;
    try {
      if ((await this.redisService.get(authCacheKey)) === '1') {
        return true;
      }
    } catch (_) {}

    const now = new Date();
    const [user, device, session] = await Promise.all([
      this.prisma.user.findUnique({
        where: { id: userId },
        select: { id: true, status: true }
      }),
      deviceId
        ? this.prisma.device.findUnique({
            where: { id: deviceId },
            select: { id: true, userId: true, status: true }
          })
        : Promise.resolve(null),
      deviceId
        ? this.prisma.session.findFirst({
            where: { userId, deviceId, expiresAt: { gt: now } },
            select: { id: true }
          })
        : Promise.resolve({ id: 'no-device' })
    ]);

    if (!user || user.status !== 'ACTIVE') return false;
    if (deviceId) {
      if (
        device &&
        (device.userId !== userId ||
          device.status === 'REVOKED' ||
          device.status === 'CONTAINED' ||
          device.status === 'DECOMMISSIONED' ||
          device.status === 'INACTIVE')
      ) {
        return false;
      }
      if (!session) return false;
    }

    this.redisService.set(authCacheKey, '1', 'EX', 15).catch(() => {});
    return true;
  }

  afterInit() {
    this.logger.log('ChatGateway initialized at /ws/chat');
    try {
      const redisSubscriber = this.redisService.getSubscriber();
      redisSubscriber.on('message', (channel: string, message: string) => {
        if (channel.startsWith('user:')) {
          const userId = channel.substring(5);
          const socketIds = this.userSockets.get(userId);
          if (socketIds && socketIds.size > 0) {
            for (const sid of socketIds) {
              const client = this.clients.get(sid);
              if (client && client.ws.readyState === WebSocket.OPEN) {
                try {
                  client.ws.send(message);
                } catch (_) {}
              }
            }
          }
        }
      });
    } catch (err: any) {
      this.logger.warn(`Redis subscriber init error in ChatGateway: ${err.message}`);
    }

    // Periodically evict dead/zombie sockets so they don't leak RAM or Redis subscriptions
    this.heartbeatInterval = setInterval(() => {
      for (const [, client] of this.clients.entries()) {
        if (!client.isAlive) {
          try { client.ws.terminate(); } catch (_) {}
          this.handleDisconnect(client.ws);
          continue;
        }
        client.isAlive = false;
        try {
          if (client.ws.readyState === WebSocket.OPEN) {
            client.ws.ping();
          }
        } catch (_) {}
      }
    }, 30000);
    if (typeof (this.heartbeatInterval as any).unref === 'function') {
      (this.heartbeatInterval as any).unref();
    }
  }

  onModuleDestroy() {
    if (this.heartbeatInterval) {
      clearInterval(this.heartbeatInterval);
      this.heartbeatInterval = undefined;
    }
  }

  async handleConnection(ws: WebSocket, req: any) {
    const socketId = this._generateId();
    (ws as any).__socketId = socketId;

    // CRITICAL: Prevent malformed WS frames or TCP resets from crashing Node.js
    ws.on('error', (err: any) => {
      this.logger.warn(`Chat WS socket error (${socketId}): ${err?.message || err}`);
      try { ws.terminate(); } catch (_) {}
      this.handleDisconnect(ws);
    });

    try {
      const authHeader = req.headers?.['authorization'];
      const bearerToken =
        typeof authHeader === 'string' && authHeader.startsWith('Bearer ')
          ? authHeader.substring(7).trim()
          : '';
      const url = new URL(req.url || '', 'ws://localhost');
      const token = bearerToken || url.searchParams.get('token') || '';
      if (!token) {
        ws.close(4001, 'Missing token');
        return;
      }

      const secret = this.configService.get<string>('JWT_SECRET');
      let payload: any;
      try {
        payload = this.jwtService.verify(token, { secret });
      } catch (verifyErr: any) {
        if (verifyErr?.name === 'TokenExpiredError') {
          const decoded = this.jwtService.verify(token, { secret, ignoreExpiration: true });
          if (decoded && !decoded.is2FaPending && decoded.sub && decoded.deviceId) {
            payload = decoded;
          } else {
            throw verifyErr;
          }
        } else {
          throw verifyErr;
        }
      }

      if (!payload?.sub || payload.is2FaPending) {
        ws.close(4001, 'Invalid or incomplete token');
        return;
      }

      const userId: string = payload.sub;
      const deviceId: string = payload.deviceId || '';

      const sessionValid = await this.verifyWsSession(userId, deviceId);
      if (!sessionValid) {
        ws.close(4001, 'Session revoked or user inactive');
        return;
      }
      if (ws.readyState !== WebSocket.OPEN) {
        return;
      }

      const client: ChatClient = { ws, userId, deviceId, isAlive: true };
      this.clients.set(socketId, client);

      ws.on('pong', () => {
        client.isAlive = true;
        this.touchUserOnline(userId);
      });

      const isFirstUserSocket = !this.userSockets.has(userId) || this.userSockets.get(userId)!.size === 0;
      if (!this.userSockets.has(userId)) {
        this.userSockets.set(userId, new Set());
      }
      const userSocketSet = this.userSockets.get(userId)!;
      // Evict oldest socket if user exceeds concurrent socket limit
      while (userSocketSet.size >= MAX_SOCKETS_PER_USER) {
        const oldestSid = userSocketSet.values().next().value;
        if (!oldestSid) break;
        const oldestClient = this.clients.get(oldestSid);
        userSocketSet.delete(oldestSid);
        this.clients.delete(oldestSid);
        try { oldestClient?.ws.close(4008, 'Too many connections'); } catch (_) {}
      }
      userSocketSet.add(socketId);

      // Mark user online immediately on WS connect (keeps presence accurate under WS-first mode)
      this.touchUserOnline(userId, true);

      // Subscribe to Redis channel once per user
      if (isFirstUserSocket) {
        try {
          await this.redisService.subscribeChannel(`user:${userId}`);
        } catch (_) {}
      }

      // Setup raw message listener
      ws.on('message', async (raw: string | Buffer) => {
        client.isAlive = true;
        try {
          const data = JSON.parse(raw.toString());
          await this._handleClientMessage(client, data);
        } catch (_) {}
      });

      this.logger.log(`Chat client connected: userId=${userId} socketId=${socketId}`);
      ws.send(JSON.stringify({ type: 'CONNECTED', userId, socketId }));
    } catch (err: any) {
      this.logger.warn(`ChatGateway auth failed: ${err.message}`);
      ws.close(4001, 'Invalid token');
    }
  }

  handleDisconnect(ws: WebSocket) {
    const socketId = (ws as any).__socketId;
    if (!socketId) return;

    const client = this.clients.get(socketId);
    if (client) {
      const userSids = this.userSockets.get(client.userId);
      if (userSids) {
        userSids.delete(socketId);
        if (userSids.size === 0) {
          this.userSockets.delete(client.userId);
          this.lastPresenceRefresh.delete(client.userId);
          this.redisService.unsubscribeChannel(`user:${client.userId}`).catch(() => {});
          this.redisService.del(`user:${client.userId}:online`).catch(() => {});
        }
      }
      this.clients.delete(socketId);
      this.logger.log(`Chat client disconnected: userId=${client.userId} socketId=${socketId}`);
    }
  }

  private async _handleClientMessage(client: ChatClient, data: any) {
    const event = data.event || data.type;
    if (!event) return;

    switch (event) {
      case 'ping':
        this.touchUserOnline(client.userId);
        if (client.ws.readyState === WebSocket.OPEN) {
          client.ws.send(JSON.stringify({ type: 'PONG', timestamp: Date.now() }));
        }
        break;

      case 'typing':
        if (data.conversationId) {
          await this.conversationsService.setTyping(
            client.userId,
            data.conversationId,
            !!data.isTyping
          );
        }
        break;

      case 'send_message':
        if (
          typeof data.conversationId === 'string' &&
          data.conversationId.length > 0 &&
          data.dto &&
          typeof data.dto === 'object' &&
          typeof data.dto.ciphertext === 'string' &&
          data.dto.ciphertext.length <= MAX_WS_PAYLOAD_BYTES
        ) {
          try {
            const result = await this.messagingService.sendMessage(
              client.userId,
              client.deviceId,
              data.conversationId,
              data.dto
            );
            if (client.ws.readyState === WebSocket.OPEN) {
              client.ws.send(JSON.stringify({
                type: 'MESSAGE_ACK',
                clientMsgId: data.clientMsgId,
                message: result
              }));
            }
          } catch (err: any) {
            if (client.ws.readyState === WebSocket.OPEN) {
              client.ws.send(JSON.stringify({
                type: 'MESSAGE_ERROR',
                clientMsgId: data.clientMsgId,
                error: err.message
              }));
            }
          }
        }
        break;

      case 'recall_message':
        if (data.messageId) {
          try {
            await this.messagingService.deleteForEveryone(client.userId, data.messageId);
            if (client.ws.readyState === WebSocket.OPEN) {
              client.ws.send(JSON.stringify({
                type: 'RECALL_ACK',
                messageId: data.messageId,
                success: true
              }));
            }
          } catch (err: any) {
            if (client.ws.readyState === WebSocket.OPEN) {
              client.ws.send(JSON.stringify({
                type: 'RECALL_ERROR',
                messageId: data.messageId,
                error: err.message
              }));
            }
          }
        }
        break;
    }
  }

  private _generateId(): string {
    return crypto.randomBytes(12).toString('hex');
  }
}
