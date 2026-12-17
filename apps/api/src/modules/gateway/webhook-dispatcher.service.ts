import { Injectable, Logger } from '@nestjs/common';
import * as crypto from 'crypto';
import * as dns from 'dns';
import * as net from 'net';

export interface WebhookTargetApp {
  id: string;
  name: string;
  webhookUrl?: string | null;
  webhookSecret?: string | null;
}

@Injectable()
export class WebhookDispatcherService {
  private readonly logger = new Logger(WebhookDispatcherService.name);
  private readonly retryDelaysMs = [2000, 10000, 30000];

  signPayload(secret: string, timestampSec: number, rawBody: string): string {
    const hmac = crypto
      .createHmac('sha256', secret)
      .update(`${timestampSec}.${rawBody}`)
      .digest('hex');
    return `t=${timestampSec},v1=${hmac}`;
  }

  /**
   * Returns true if an IPv4 or IPv6 address belongs to loopback, link-local,
   * cloud metadata, or private RFC1918/ULA ranges.
   */
  isPrivateOrReservedIp(ipRaw: string): boolean {
    const ip = (ipRaw || '').trim().toLowerCase().replace(/^::ffff:/, '');
    if (net.isIPv4(ip)) {
      const parts = ip.split('.').map(Number);
      if (parts.length !== 4 || parts.some((n) => Number.isNaN(n))) return true;
      const [a, b] = parts;
      if (a === 0 || a === 10 || a === 127) return true;
      if (a === 169 && b === 254) return true; // link-local & cloud metadata (169.254.169.254)
      if (a === 172 && b >= 16 && b <= 31) return true;
      if (a === 192 && b === 168) return true;
      if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT
      if (a >= 224) return true; // multicast / reserved
      return false;
    }
    if (net.isIPv6(ip)) {
      if (ip === '::' || ip === '::1') return true;
      if (ip.startsWith('fc') || ip.startsWith('fd')) return true; // ULA fc00::/7
      if (ip.startsWith('fe8') || ip.startsWith('fe9') || ip.startsWith('fea') || ip.startsWith('feb')) {
        return true; // link-local fe80::/10
      }
      if (ip.startsWith('ff')) return true; // multicast
      return false;
    }
    return true;
  }

  async assertSafeWebhookUrl(urlStr?: string | null): Promise<{ safe: boolean; reason?: string }> {
    if (!urlStr) return { safe: false, reason: 'Webhook URL belum dikonfigurasi' };
    let parsed: URL;
    try {
      parsed = new URL(urlStr);
    } catch {
      return { safe: false, reason: 'Format Webhook URL tidak valid' };
    }
    if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') {
      return { safe: false, reason: 'Webhook URL wajib menggunakan protokol http atau https' };
    }

    const allowPrivate = process.env.ALLOW_PRIVATE_WEBHOOKS === 'true';
    const host = parsed.hostname.toLowerCase();
    if (!allowPrivate) {
      if (
        host === 'localhost' ||
        host.endsWith('.localhost') ||
        host.endsWith('.local') ||
        host.endsWith('.internal')
      ) {
        return { safe: false, reason: `Host internal (${host}) diblokir oleh proteksi SSRF` };
      }

      if (net.isIP(host)) {
        if (this.isPrivateOrReservedIp(host)) {
          return { safe: false, reason: `Alamat IP privat/terlarang (${host}) diblokir oleh proteksi SSRF` };
        }
      } else {
        try {
          const resolved = await dns.promises.lookup(host, { all: true });
          if (!resolved.length) {
            return { safe: false, reason: `Hostname (${host}) tidak dapat di-resolve` };
          }
          for (const entry of resolved) {
            if (this.isPrivateOrReservedIp(entry.address)) {
              return {
                safe: false,
                reason: `Hostname (${host}) mengarah ke IP privat (${entry.address}) dan diblokir oleh proteksi SSRF`,
              };
            }
          }
        } catch {
          return { safe: false, reason: `Gagal me-resolve DNS untuk host ${host}` };
        }
      }
    }

    return { safe: true };
  }

  /**
   * Fires a signed HMAC-SHA256 webhook asynchronously with SSRF protection & up to 3 retries.
   */
  dispatch(app: WebhookTargetApp, eventName: string, data: Record<string, any>): void {
    if (!app.webhookUrl) return;
    this.sendAttempt(app, eventName, data, 0).catch(() => {});
  }

  private async sendAttempt(
    app: WebhookTargetApp,
    eventName: string,
    data: Record<string, any>,
    attemptIndex: number
  ): Promise<void> {
    const check = await this.assertSafeWebhookUrl(app.webhookUrl);
    if (!check.safe) {
      this.logger.warn(`Blocked unsafe webhook to ${app.name}: ${check.reason}`);
      return;
    }

    const url = app.webhookUrl!;
    const ts = Math.floor(Date.now() / 1000);
    const body = JSON.stringify({
      event: eventName,
      timestamp: ts,
      appId: app.id,
      data,
    });
    const signature = app.webhookSecret
      ? this.signPayload(app.webhookSecret, ts, body)
      : '';

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 5000);
    if (typeof (timeout as any).unref === 'function') (timeout as any).unref();

    try {
      const res = await fetch(url, {
        method: 'POST',
        redirect: 'error', // Prevent SSRF bypass via HTTP 302 redirects to private IPs
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'LAJU-Verify-Webhook/1.0',
          'X-LAJU-Event': eventName,
          'X-LAJU-Timestamp': String(ts),
          ...(signature ? { 'X-LAJU-Signature': signature } : {}),
        },
        body,
        signal: controller.signal,
      });

      if (res.ok) {
        return;
      }
      throw new Error(`HTTP ${res.status}`);
    } catch (err: any) {
      if (attemptIndex < this.retryDelaysMs.length) {
        const delay = this.retryDelaysMs[attemptIndex];
        this.logger.warn(
          `Webhook ${eventName} to ${app.name} failed (${err?.message || err}); retrying in ${delay}ms`
        );
        const timer = setTimeout(() => {
          this.sendAttempt(app, eventName, data, attemptIndex + 1).catch(() => {});
        }, delay);
        if (typeof (timer as any).unref === 'function') (timer as any).unref();
      } else {
        this.logger.warn(
          `Webhook ${eventName} to ${app.name} exhausted retries: ${err?.message || err}`
        );
      }
    } finally {
      clearTimeout(timeout);
    }
  }

  /**
   * Synchronous webhook connectivity test for Backoffice Admin UI.
   */
  async testWebhook(app: WebhookTargetApp): Promise<{
    delivered: boolean;
    statusCode?: number;
    latencyMs: number;
    error?: string;
  }> {
    const check = await this.assertSafeWebhookUrl(app.webhookUrl);
    if (!check.safe) {
      return { delivered: false, latencyMs: 0, error: check.reason || 'Webhook URL tidak valid' };
    }

    const started = Date.now();
    const ts = Math.floor(started / 1000);
    const body = JSON.stringify({
      event: 'webhook.test',
      timestamp: ts,
      appId: app.id,
      data: {
        message: 'LAJU Verify webhook connectivity test',
        appName: app.name,
      },
    });
    const signature = app.webhookSecret
      ? this.signPayload(app.webhookSecret, ts, body)
      : '';

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 6000);

    try {
      const res = await fetch(app.webhookUrl!, {
        method: 'POST',
        redirect: 'error',
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'LAJU-Verify-Webhook/1.0',
          'X-LAJU-Event': 'webhook.test',
          'X-LAJU-Timestamp': String(ts),
          ...(signature ? { 'X-LAJU-Signature': signature } : {}),
        },
        body,
        signal: controller.signal,
      });
      const latencyMs = Date.now() - started;
      return {
        delivered: res.ok,
        statusCode: res.status,
        latencyMs,
        error: res.ok ? undefined : `Endpoint merespons HTTP ${res.status}`,
      };
    } catch (err: any) {
      return {
        delivered: false,
        latencyMs: Date.now() - started,
        error: err?.name === 'AbortError' ? 'Timeout setelah 6 detik' : (err?.message || 'Gagal menghubungi URL webhook'),
      };
    } finally {
      clearTimeout(timeout);
    }
  }
}
