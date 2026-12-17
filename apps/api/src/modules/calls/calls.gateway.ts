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
    private readonly redisService: RedisService
  ) {}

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
      // Extract JWT from query string: /ws/calls?token=xxx
      const url = new URL(req.url || '', 'ws://localhost');
      const token = url.searchParams.get('token') || '';
      if (!token) {
        ws.close(4001, 'Missing token');
        return;
      }

      const secret = this.configService.get<string>('JWT_SECRET');
      const payload = this.jwtService.verify(token, { secret });
      const userId: string = payload.sub;
      const deviceId: string = payload.deviceId || '';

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
            this.handleJoinCall(ws, data);
          } else if (event === 'webrtc_offer') {
            this.handleWebRTCOffer(ws, data);
          } else if (event === 'webrtc_answer') {
            this.handleWebRTCAnswer(ws, data);
          } else if (event === 'ice_candidate') {
            this.handleIceCandidate(ws, data);
          } else if (event === 'restart_ice') {
            this.handleRestartIce(ws, data);
          } else if (event === 'call_event') {
            this.handleCallEvent(ws, data);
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
  handleJoinCall(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId) return;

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
  handleWebRTCOffer(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; sdp: any; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId || !data?.sdp) return;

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
  handleWebRTCAnswer(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; sdp: any; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId || !data?.sdp) return;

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
  handleIceCandidate(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; candidate: any; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId) return;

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
  handleRestartIce(@ConnectedSocket() ws: WebSocket, @MessageBody() data: { callId: string; targetUserId?: string }) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId) return;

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
  handleCallEvent(
    @ConnectedSocket() ws: WebSocket,
    @MessageBody() data: { callId: string; event: string; payload?: any; targetUserId?: string }
  ) {
    const socketId = (ws as any).__socketId;
    const client = this.clients.get(socketId);
    if (!client || !data?.callId || !data?.event) return;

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
    return Math.random().toString(36).substring(2, 15) + Math.random().toString(36).substring(2, 15);
  }
}
