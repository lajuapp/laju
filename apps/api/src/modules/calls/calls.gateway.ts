import {
  WebSocketGateway,
  WebSocketServer,
  SubscribeMessage,
  OnGatewayConnection,
  OnGatewayDisconnect,
  OnGatewayInit,
  MessageBody,
  ConnectedSocket
} from '@nestjs/websockets';
import { Server, WebSocket } from 'ws';
import { Logger, OnModuleDestroy } from '@nestjs/common';
import { JwtService } from '@nestjs/jwt';
import { ConfigService } from '@nestjs/config';
import * as crypto from 'crypto';
import { PrismaService } from '../../infrastructure/prisma/prisma.service';
import { RedisService } from '../../infrastructure/redis/redis.service';

interface CallClient {
  ws: WebSocket;
  userId: string;
  deviceId: string;
  callId?: string;
  isAlive: boolean;
}

const MAX_CALL_WS_PAYLOAD_BYTES = 256 * 1024; // 256 KB cap per signaling frame
const MAX_CALL_SOCKETS_PER_USER = 8;

@WebSocketGateway({
  path: '/ws/calls',
  maxPayload: MAX_CALL_WS_PAYLOAD_BYTES,
  cors: { origin: '*' }
})
export class CallSignalingGateway implements OnGatewayConnection, OnGatewayDisconnect, OnGatewayInit, OnModuleDestroy {
  @WebSocketServer()
  server!: Server;

  private readonly logger = new Logger(CallSignalingGateway.name);
  private clients = new Map<string, CallClient>(); // socketId -> CallClient
  private userSockets = new Map<string, Set<string>>(); // userId -> Set<socketId>
  private callRooms = new Map<string, Set<string>>(); // callId -> Set<socketId>
  private heartbeatInterval?: NodeJS.Timeout;

  constructor(
    private readonly jwtService: JwtService,
    private readonly configService: ConfigService,
    private readonly prisma: PrismaService,
    private readonly redisService: RedisService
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

  private async isCallParticipant(callId: string, userId: string): Promise<boolean> {
    if (!callId || !userId) return false;
    try {
      const participant = await this.prisma.callParticipant.findFirst({
        where: { callId, userId },
        select: { id: true }
      });
      return !!participant;
    } catch {
      return false;
    }
  }

  private async verifySignalAuthorization(client: CallClient, callId: string): Promise<boolean> {
    if (client.callId === callId) return true;
    const isMember = await this.isCallParticipant(callId, client.userId);
    return isMember;
  }

  afterInit() {
    this.logger.log('CallSignalingGateway initialized at /ws/calls (dedicated call:user:* Redis channel)');
    try {
      const redisSubscriber = this.redisService.getSubscriber();
      // Dedicated call signaling channel: completely isolated from chat `user:*` traffic
      // so CallSignalingGateway never parses chat messages or media payloads.
      redisSubscriber.on('message', (channel: string, message: string) => {
        if (channel.startsWith('call:user:')) {
          const userId = channel.substring('call:user:'.length);
          this._sendToUser(userId, message);
        }
      });
    } catch (err: any) {
      this.logger.warn(`Redis subscriber init error in CallSignalingGateway: ${err.message}`);
    }

    this.heartbeatInterval = setInterval(() => {
      for (const [sid, client] of this.clients.entries()) {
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
      this.logger.warn(`Call WS socket error (${socketId}): ${err?.message || err}`);
      try { ws.terminate(); } catch (_) {}
      this.handleDisconnect(ws);
    });

    try {
      // Prefer Authorization: Bearer header (avoids leaking JWT into proxy URL logs);
      // keep ?token= query fallback for legacy mobile clients.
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

      const client: CallClient = { ws, userId, deviceId, isAlive: true };
      this.clients.set(socketId, client);

      ws.on('pong', () => {
        client.isAlive = true;
      });

      const isFirstUserSocket = !this.userSockets.has(userId) || this.userSockets.get(userId)!.size === 0;
      if (!this.userSockets.has(userId)) {
        this.userSockets.set(userId, new Set());
      }
      const userSocketSet = this.userSockets.get(userId)!;
      while (userSocketSet.size >= MAX_CALL_SOCKETS_PER_USER) {
        const oldestSid = userSocketSet.values().next().value;
        if (!oldestSid) break;
        const oldestClient = this.clients.get(oldestSid);
        if (oldestClient?.callId) {
          const oldRoom = this.callRooms.get(oldestClient.callId);
          if (oldRoom) {
            oldRoom.delete(oldestSid);
            if (oldRoom.size === 0) this.callRooms.delete(oldestClient.callId);
          }
        }
        userSocketSet.delete(oldestSid);
        this.clients.delete(oldestSid);
        try { oldestClient?.ws.close(4008, 'Too many connections'); } catch (_) {}
      }
      userSocketSet.add(socketId);

      if (isFirstUserSocket) {
        this.redisService.subscribeChannel(`call:user:${userId}`).catch(() => {});
      }

      this.logger.log(`Client connected: userId=${userId} socketId=${socketId}`);

      // Attach raw message listener for maximum client compatibility
      ws.on('message', (raw: string | Buffer) => {
        client.isAlive = true;
        try {
          const parsed = JSON.parse(raw.toString());
          const event = (parsed.event || parsed.type || '').toString().toLowerCase();
          const data = parsed.data || parsed;
          if (event === 'join_call') {
            this.handleJoinCall(ws, data).catch(() => {});
          } else if (event === 'webrtc_offer') {
            this.handleWebRTCOffer(ws, data).catch(() => {});
          } else if (event === 'webrtc_answer') {
            this.handleWebRTCAnswer(ws, data).catch(() => {});
          } else if (event === 'ice_candidate') {
            this.handleIceCandidate(ws, data).catch(() => {});
          } else if (event === 'restart_ice') {
            this.handleRestartIce(ws, data).catch(() => {});
          } else if (event === 'call_event') {
            this.handleCallEvent(ws, data).catch(() => {});
          } else if (event === 'ping') {
            if (ws.readyState === WebSocket.OPEN) {
              ws.send(JSON.stringify({ type: 'PONG', timestamp: Date.now() }));
            }
          }
        } catch (_) {}
      });

      ws.send(JSON.stringify({ type: 'CONNECTED', userId, socketId }));
    } catch (err: any) {
      this.logger.warn(`Auth failed: ${err.message}`);
      ws.close(4001, 'Invalid token');
    }
  }

  handleDisconnect(ws: WebSocket) {
    const socketId = (ws as any).__socketId;
    if (!socketId) return;

    const client = this.clients.get(socketId);
    if (client) {
      // Remove from call room
      if (client.callId) {
        const room = this.callRooms.get(client.callId);
        if (room) {
          room.delete(socketId);
          if (room.size === 0) this.callRooms.delete(client.callId);
        }
      }

      // Remove from user sockets
      const userSids = this.userSockets.get(client.userId);
      if (userSids) {
        userSids.delete(socketId);
        if (userSids.size === 0) {
          this.userSockets.delete(client.userId);
          this.redisService.unsubscribeChannel(`call:user:${client.userId}`).catch(() => {});
        }
      }

      this.clients.delete(socketId);
      this.logger.log(`Client disconnected: userId=${client.userId} socketId=${socketId}`);
    }
  }

  // ── Handled via raw ws.on('message') routing below ──
  // NestJS WS @SubscribeMessage works for platform-ws but we handle manually for flexibility

  @SubscribeMessage('join_call')
  async handleJoinCall(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId) return;

    const authorized = await this.isCallParticipant(data.callId, client.userId);
    if (!authorized) {
      this.logger.warn(`Unauthorized join_call attempt by ${client.userId} for call ${data.callId}`);
      if (ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({ type: 'CALL_ERROR', callId: data.callId, error: 'Not a participant of this call' }));
      }
      return;
    }

    // Leave any previously joined call room before joining the new one
    if (client.callId && client.callId !== data.callId) {
      const prevRoom = this.callRooms.get(client.callId);
      if (prevRoom) {
        prevRoom.delete(socketId);
        if (prevRoom.size === 0) this.callRooms.delete(client.callId);
      }
    }

    client.callId = data.callId;
    if (!this.callRooms.has(data.callId)) {
      this.callRooms.set(data.callId, new Set());
    }
    this.callRooms.get(data.callId)!.add(socketId);

    this.logger.log(`User ${client.userId} joined call room ${data.callId}`);

    // Notify others in the room
    this._broadcastToCallRoom(data.callId, JSON.stringify({
      type: 'PEER_JOINED',
      callId: data.callId,
      userId: client.userId
    }), socketId);
  }

  @SubscribeMessage('webrtc_offer')
  async handleWebRTCOffer(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; sdp: any; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId || !data?.sdp) return;
    if (!(await this.verifySignalAuthorization(client, data.callId))) return;

    this.logger.log(`WebRTC Offer from ${client.userId} for call ${data.callId}`);

    const payload = JSON.stringify({
      type: 'WEBRTC_OFFER',
      callId: data.callId,
      sdp: data.sdp,
      fromUserId: client.userId,
      fromDeviceId: client.deviceId
    });

    this._dispatchSignal(data.callId, payload, socketId, data.targetUserId);
  }

  @SubscribeMessage('webrtc_answer')
  async handleWebRTCAnswer(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; sdp: any; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId || !data?.sdp) return;
    if (!(await this.verifySignalAuthorization(client, data.callId))) return;

    this.logger.log(`WebRTC Answer from ${client.userId} for call ${data.callId}`);

    const payload = JSON.stringify({
      type: 'WEBRTC_ANSWER',
      callId: data.callId,
      sdp: data.sdp,
      fromUserId: client.userId,
      fromDeviceId: client.deviceId
    });

    this._dispatchSignal(data.callId, payload, socketId, data.targetUserId);
  }

  @SubscribeMessage('ice_candidate')
  async handleIceCandidate(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; candidate: any; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId) return;
    if (!(await this.verifySignalAuthorization(client, data.callId))) return;

    const payload = JSON.stringify({
      type: 'ICE_CANDIDATE',
      callId: data.callId,
      candidate: data.candidate,
      fromUserId: client.userId,
      fromDeviceId: client.deviceId
    });

    this._dispatchSignal(data.callId, payload, socketId, data.targetUserId);
  }

  @SubscribeMessage('restart_ice')
  async handleRestartIce(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId) return;
    if (!(await this.verifySignalAuthorization(client, data.callId))) return;

    this.logger.log(`ICE Restart requested by ${client.userId} for call ${data.callId}`);

    const payload = JSON.stringify({
      type: 'RESTART_ICE',
      callId: data.callId,
      fromUserId: client.userId,
      fromDeviceId: client.deviceId
    });

    this._dispatchSignal(data.callId, payload, socketId, data.targetUserId);
  }

  @SubscribeMessage('call_event')
  async handleCallEvent(
    @ConnectedSocket() ws: WebSocket,
    @MessageBody() data: { callId: string; event: string; payload?: any; targetUserId?: string }
  ) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId || !data?.event) return;
    if (!(await this.verifySignalAuthorization(client, data.callId))) return;

    const message = JSON.stringify({
      type: data.event,
      callId: data.callId,
      fromUserId: client.userId,
      payload: data.payload
    });

    this._dispatchSignal(data.callId, message, socketId, data.targetUserId);
  }

  // ── Public API for broadcasting from service layer ──
  notifyUser(userId: string, message: object) {
    this._sendToUser(userId, JSON.stringify(message));
  }

  notifyCallRoom(callId: string, message: object, excludeSocketId?: string) {
    this._broadcastToCallRoom(callId, JSON.stringify(message), excludeSocketId);
  }

  dispatchSignalFromUser(callId: string, fromUserId: string, message: object, targetUserId?: string) {
    const serialized = JSON.stringify(message);
    const targetSocketIds = new Set<string>();

    const room = this.callRooms.get(callId);
    if (room) {
      for (const sid of room) {
        const c = this.clients.get(sid);
        if (c && c.userId !== fromUserId) {
          targetSocketIds.add(sid);
        }
      }
    }

    if (targetUserId && targetUserId !== fromUserId) {
      const userSids = this.userSockets.get(targetUserId);
      if (userSids) {
        for (const sid of userSids) {
          targetSocketIds.add(sid);
        }
      }
    }

    for (const sid of targetSocketIds) {
      const c = this.clients.get(sid);
      if (c && c.ws.readyState === WebSocket.OPEN) {
        try { c.ws.send(serialized); } catch (_) {}
      }
    }
  }

  private _sendToUser(userId: string, message: string) {
    const sids = this.userSockets.get(userId);
    if (!sids) return;
    for (const sid of sids) {
      const c = this.clients.get(sid);
      if (c && c.ws.readyState === WebSocket.OPEN) {
        try { c.ws.send(message); } catch (_) {}
      }
    }
  }

  private _broadcastToCallRoom(callId: string, message: string, excludeSocketId?: string) {
    const room = this.callRooms.get(callId);
    if (!room) return;
    for (const sid of room) {
      if (sid === excludeSocketId) continue;
      const c = this.clients.get(sid);
      if (c && c.ws.readyState === WebSocket.OPEN) {
        try { c.ws.send(message); } catch (_) {}
      }
    }
  }

  private _dispatchSignal(callId: string, message: string, excludeSocketId?: string, targetUserId?: string) {
    const targetSocketIds = new Set<string>();

    const room = this.callRooms.get(callId);
    if (room) {
      for (const sid of room) {
        if (sid !== excludeSocketId) {
          targetSocketIds.add(sid);
        }
      }
    }

    if (targetUserId) {
      const userSids = this.userSockets.get(targetUserId);
      if (userSids) {
        for (const sid of userSids) {
          if (sid !== excludeSocketId) {
            targetSocketIds.add(sid);
          }
        }
      }
    }

    for (const sid of targetSocketIds) {
      const c = this.clients.get(sid);
      if (c && c.ws.readyState === WebSocket.OPEN) {
        try { c.ws.send(message); } catch (_) {}
      }
    }
  }

  private _generateId(): string {
    return crypto.randomBytes(12).toString('hex');
  }
}
