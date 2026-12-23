import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import * as crypto from 'crypto';
import * as fs from 'fs';
import * as http2 from 'http2';

export interface GotifyMessage {
  title?: string;
  message: string;
  priority?: number;
}

export interface PushCallData {
  callId: string;
  callerName: string;
  isVideo?: boolean;
  isGroup?: boolean;
  groupName?: string;
  conversationId?: string;
}

export interface PushNotificationPayload {
  targetToken?: string;
  title: string;
  message: string;
  conversationId?: string;
  priority?: number;
  callData?: PushCallData;
}

const GOTIFY_TIMEOUT_MS = 5_000;
const APNS_TIMEOUT_MS = 6_000;

@Injectable()
export class GotifyService {
  private readonly logger = new Logger(GotifyService.name);
  private readonly gotifyUrl: string;
  private token: string;
  private readonly fcmServerKey: string;

  // Direct Apple APNs HTTP/2 configuration (zero FCM dependency for iOS)
  private readonly apnsKeyId: string;
  private readonly apnsTeamId: string;
  private readonly apnsBundleId: string;
  private readonly apnsSandbox: boolean;
  private readonly apnsPrivateKey: string;
  private cachedApnsJwt: { token: string; issuedAtSec: number } | null = null;

  constructor(private readonly configService: ConfigService) {
    this.gotifyUrl = this.configService.get<string>('GOTIFY_URL') || 'http://localhost:80';
    this.token = this.configService.get<string>('GOTIFY_CLIENT_TOKEN') || '';
    this.fcmServerKey = this.configService.get<string>('FCM_SERVER_KEY') || '';

    this.apnsKeyId = (this.configService.get<string>('APNS_KEY_ID') || '').trim();
    this.apnsTeamId = (this.configService.get<string>('APNS_TEAM_ID') || '').trim();
    this.apnsBundleId = (this.configService.get<string>('APNS_BUNDLE_ID') || 'com.laju.mobile').trim();
    this.apnsSandbox = (this.configService.get<string>('APNS_SANDBOX') || '').toLowerCase() === 'true';
    this.apnsPrivateKey = this.loadApnsPrivateKey();
  }

  private loadApnsPrivateKey(): string {
    const inline = (this.configService.get<string>('APNS_PRIVATE_KEY') || '').trim();
    if (inline) {
      if (inline.includes('BEGIN PRIVATE KEY')) {
        return inline.replace(/\\n/g, '\n');
      }
      try {
        const decoded = Buffer.from(inline, 'base64').toString('utf8');
        if (decoded.includes('BEGIN PRIVATE KEY')) return decoded;
      } catch (_) {}
      return inline.replace(/\\n/g, '\n');
    }
    const keyPath = (this.configService.get<string>('APNS_PRIVATE_KEY_PATH') || '').trim();
    if (keyPath && fs.existsSync(keyPath)) {
      try {
        return fs.readFileSync(keyPath, 'utf8');
      } catch (err: any) {
        this.logger.warn(`Failed reading APNS_PRIVATE_KEY_PATH: ${err.message}`);
      }
    }
    return '';
  }

  private getApnsJwt(): string | null {
    if (!this.apnsKeyId || !this.apnsTeamId || !this.apnsPrivateKey) {
      return null;
    }
    const nowSec = Math.floor(Date.now() / 1000);
    // Apple APNs tokens are valid for 60 minutes; rotate safely at 50 minutes
    if (this.cachedApnsJwt && nowSec - this.cachedApnsJwt.issuedAtSec < 3000) {
      return this.cachedApnsJwt.token;
    }
    try {
      const header = Buffer.from(JSON.stringify({ alg: 'ES256', kid: this.apnsKeyId })).toString('base64url');
      const claims = Buffer.from(JSON.stringify({ iss: this.apnsTeamId, iat: nowSec })).toString('base64url');
      const unsigned = `${header}.${claims}`;
      const signer = crypto.createSign('SHA256');
      signer.update(unsigned);
      signer.end();
      const signature = signer.sign({
        key: this.apnsPrivateKey,
        dsaEncoding: 'ieee-p1363',
      }).toString('base64url');
      const jwt = `${unsigned}.${signature}`;
      this.cachedApnsJwt = { token: jwt, issuedAtSec: nowSec };
      return jwt;
    } catch (err: any) {
      this.logger.warn(`Failed to sign APNs ES256 JWT: ${err.message}`);
      return null;
    }
  }

  private async sendApnsHttp2(
    deviceTokenHex: string,
    isVoip: boolean,
    bodyPayload: Record<string, any>
  ): Promise<boolean> {
    const jwt = this.getApnsJwt();
    if (!jwt) {
      this.logger.debug('APNs credentials (APNS_KEY_ID / APNS_TEAM_ID / APNS_PRIVATE_KEY) not configured; skipping iOS APNs push');
      return false;
    }
    const cleanHex = deviceTokenHex.replace(/[^a-fA-F0-9]/g, '');
    if (cleanHex.length < 32) {
      return false;
    }

    const host = this.apnsSandbox
      ? 'https://api.sandbox.push.apple.com'
      : 'https://api.push.apple.com';
    const topic = isVoip ? `${this.apnsBundleId}.voip` : this.apnsBundleId;
    const payloadStr = JSON.stringify(bodyPayload);

    return new Promise<boolean>((resolve) => {
      let settled = false;
      const done = (ok: boolean) => {
        if (!settled) {
          settled = true;
          resolve(ok);
        }
      };

      let client: http2.ClientHttp2Session | null = null;
      const timer = setTimeout(() => {
        try { client?.close(); } catch (_) {}
        done(false);
      }, APNS_TIMEOUT_MS);

      try {
        client = http2.connect(host);
        client.on('error', (err) => {
          clearTimeout(timer);
          this.logger.debug(`APNs HTTP/2 connection error: ${err.message}`);
          done(false);
        });

        const req = client.request({
          ':method': 'POST',
          ':path': `/3/device/${cleanHex}`,
          authorization: `bearer ${jwt}`,
          'apns-topic': topic,
          'apns-push-type': isVoip ? 'voip' : 'alert',
          'apns-priority': '10',
          'apns-expiration': isVoip ? String(Math.floor(Date.now() / 1000) + 45) : '0',
          'content-type': 'application/json',
        });

        let statusCode = 0;
        let respBody = '';
        req.on('response', (headers) => {
          statusCode = Number(headers[':status'] || 0);
        });
        req.setEncoding('utf8');
        req.on('data', (chunk) => { respBody += chunk; });
        req.on('end', () => {
          clearTimeout(timer);
          try { client?.close(); } catch (_) {}
          if (statusCode === 200) {
            done(true);
          } else {
            this.logger.warn(`APNs push (${isVoip ? 'voip' : 'alert'}) failed with HTTP ${statusCode}: ${respBody}`);
            done(false);
          }
        });
        req.on('error', (err) => {
          clearTimeout(timer);
          try { client?.close(); } catch (_) {}
          this.logger.debug(`APNs stream error: ${err.message}`);
          done(false);
        });
        req.end(payloadStr);
      } catch (err: any) {
        clearTimeout(timer);
        try { client?.close(); } catch (_) {}
        this.logger.debug(`APNs dispatch exception: ${err.message}`);
        done(false);
      }
    });
  }

  private async getOrProvisionAppToken(): Promise<string | null> {
    const username = this.configService.get<string>('GOTIFY_DEFAULTUSER_NAME') || 'lajuadmin';
    const password = this.configService.get<string>('GOTIFY_DEFAULTUSER_PASS') || 'laju_gotify_secure_pass_123';
    const authHeader = 'Basic ' + Buffer.from(`${username}:${password}`).toString('base64');

    try {
      const appsRes = await fetch(`${this.gotifyUrl}/application`, {
        headers: { Authorization: authHeader },
        signal: AbortSignal.timeout(GOTIFY_TIMEOUT_MS),
      });
      if (appsRes.ok) {
        const apps = await appsRes.json();
        if (Array.isArray(apps) && apps.length > 0) {
          const found = apps.find((a: any) => a.name === 'LajuMessenger') || apps[0];
          if (found && found.token) {
            this.token = found.token;
            return found.token;
          }
        }
      }

      const createRes = await fetch(`${this.gotifyUrl}/application`, {
        method: 'POST',
        headers: {
          Authorization: authHeader,
          'Content-Type': 'application/json'
        },
        body: JSON.stringify({
          name: 'LajuMessenger',
          description: 'Laju Secure Messenger Push Service'
        }),
        signal: AbortSignal.timeout(GOTIFY_TIMEOUT_MS),
      });

      if (createRes.ok) {
        const newApp = await createRes.json();
        if (newApp && newApp.token) {
          this.token = newApp.token;
          this.logger.log(`Provisioned new Gotify Application Token successfully`);
          return newApp.token;
        }
      }
    } catch (e: any) {
      this.logger.debug(`Could not auto-provision Gotify app token: ${e.message}`);
    }
    return null;
  }

  /**
   * Send a high-priority push notification (Heads-up notification for killed app state)
   */
  async sendPushNotification(params: PushNotificationPayload): Promise<boolean> {
    const { targetToken, title, message, conversationId, priority = 6, callData } = params;
    let delivered = false;

    // 0. Direct Apple APNs HTTP/2 Push (iOS Alert & PushKit VoIP CallKit)
    if (targetToken && targetToken.startsWith('apns_voip_')) {
      // Strictly send VoIP push ONLY for real incoming calls (Apple iOS 13+ CallKit policy)
      if (!callData) {
        return false;
      }
      const hex = targetToken.substring('apns_voip_'.length);
      return this.sendApnsHttp2(hex, true, {
        callId: callData.callId,
        callerName: callData.callerName,
        isVideo: !!callData.isVideo,
        isGroup: !!callData.isGroup,
        groupName: callData.groupName || '',
        conversationId: callData.conversationId || conversationId || '',
      });
    }

    if (targetToken && targetToken.startsWith('apns_')) {
      const hex = targetToken.substring('apns_'.length);
      return this.sendApnsHttp2(hex, false, {
        aps: {
          alert: { title, body: message },
          sound: 'default',
          'mutable-content': 1,
        },
        conversationId: conversationId || '',
        ...(callData ? {
          type: 'call',
          callId: callData.callId,
          callerName: callData.callerName,
          isVideo: !!callData.isVideo,
        } : { type: 'chat' }),
      });
    }

    // 1. Try sending via Gotify (use specific token or fallback to provisioned app token for gotify_device_*)
    let activeGotifyToken =
      targetToken && !targetToken.startsWith('fcm_') && !targetToken.startsWith('gotify_device_')
        ? targetToken
        : (!targetToken || targetToken.startsWith('gotify_device_') ? (this.token || (await this.getOrProvisionAppToken())) : null);
    if (activeGotifyToken) {
      try {
        const payload: any = {
          title,
          message,
          priority: Math.max(priority, 6), // Priority >= 6 triggers popup/heads-up notification on Android
          extras: {
            'client::notification': {
              click: {
                url: conversationId ? `laju://conversation/${conversationId}` : 'laju://home'
              }
            }
          }
        };

        let res = await fetch(`${this.gotifyUrl}/message?token=${activeGotifyToken}`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
          signal: AbortSignal.timeout(GOTIFY_TIMEOUT_MS),
        });

        if (res.ok) {
          delivered = true;
          this.logger.debug(`Gotify push sent successfully for conversation: ${conversationId}`);
        } else {
          this.logger.debug(`Gotify push request responded with status: ${res.status}`);
        }
      } catch (err: any) {
        this.logger.debug(`Failed to dispatch Gotify push notification: ${err.message}`);
      }
    }

    // 2. If target is FCM token and FCM server key is configured
    if (targetToken && (targetToken.startsWith('fcm_') || this.fcmServerKey)) {
      try {
        if (this.fcmServerKey) {
          const fcmPayload = {
            to: targetToken,
            priority: 'high',
            notification: {
              title,
              body: message,
              sound: 'default'
            },
            data: {
              conversationId,
              click_action: 'FLUTTER_NOTIFICATION_CLICK'
            }
          };

          const fcmRes = await fetch('https://fcm.googleapis.com/fcm/send', {
            method: 'POST',
            headers: {
              'Content-Type': 'application/json',
              Authorization: `key=${this.fcmServerKey}`
            },
            body: JSON.stringify(fcmPayload),
            signal: AbortSignal.timeout(GOTIFY_TIMEOUT_MS),
          });

          if (fcmRes.ok) {
            delivered = true;
            this.logger.debug(`FCM push sent successfully to token ${targetToken.substring(0, 10)}...`);
          }
        }
      } catch (err: any) {
        this.logger.warn(`Failed to dispatch FCM push notification: ${err.message}`);
      }
    }

    return delivered;
  }

  async sendWakeup(conversationId: string, customToken?: string): Promise<boolean> {
    const token = customToken || this.token;
    if (!token) {
      this.logger.debug('Gotify token not configured, skipping wakeup notification');
      return false;
    }

    try {
      const payload = {
        title: 'Wakeup',
        message: JSON.stringify({
          type: 'message_available',
          conversation: conversationId
        }),
        priority: 6
      };

      const res = await fetch(`${this.gotifyUrl}/message?token=${token}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(GOTIFY_TIMEOUT_MS),
      });

      if (!res.ok) {
        this.logger.warn(`Gotify wakeup request failed with status: ${res.status}`);
        return false;
      }
      return true;
    } catch (err: any) {
      this.logger.warn(`Failed to send Gotify wakeup: ${err.message}`);
      return false;
    }
  }
}
