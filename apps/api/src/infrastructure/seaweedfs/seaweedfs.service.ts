import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Request, Response } from 'express';
import { Readable } from 'stream';
import { pipeStreamSafely } from '../../common/utils/safe-stream';

const UPLOAD_TIMEOUT_MS = 60_000;
const STREAM_HEADERS_TIMEOUT_MS = 30_000;
const META_TIMEOUT_MS = 10_000;

const UNSAFE_INLINE_MIME_PREFIXES = [
  'text/html',
  'application/xhtml',
  'image/svg',
  'text/javascript',
  'application/javascript',
  'application/x-javascript',
  'text/xml',
  'application/xml',
];

@Injectable()
export class SeaweedFsService {
  private readonly logger = new Logger(SeaweedFsService.name);
  private readonly filerUrl: string;

  constructor(private readonly configService: ConfigService) {
    this.filerUrl = (this.configService.get<string>('SEAWEEDFS_FILER_URL') || 'http://localhost:8888').replace(/\/+$/, '');
  }

  private sanitizeBlobPath(blobPath: string): string | null {
    const clean = (blobPath || '').replace(/^\/+/, '').trim();
    if (!clean || clean.includes('..') || clean.includes('\\') || /[\x00-\x1f]/.test(clean)) {
      return null;
    }
    return clean;
  }

  private isUnsafeInlineMime(mime: string): boolean {
    const lower = (mime || '').toLowerCase().split(';')[0].trim();
    return UNSAFE_INLINE_MIME_PREFIXES.some((prefix) => lower.startsWith(prefix));
  }

  /**
   * Uploads a binary buffer to SeaweedFS Filer under /blobs/:blobPath.
   * Tries HTTP PUT first (standard SeaweedFS streaming upload), with fallback to multipart POST.
   */
  async uploadBlob(blobPath: string, buffer: Buffer, contentType: string = 'application/octet-stream'): Promise<boolean> {
    const cleanPath = this.sanitizeBlobPath(blobPath);
    if (!cleanPath) {
      throw new Error('Invalid SeaweedFS blob path');
    }
    const targetUrl = `${this.filerUrl}/blobs/${cleanPath}`;

    try {
      // Method 1: HTTP PUT with raw binary payload and Content-Type header (standard for weed filer)
      const putRes = await fetch(targetUrl, {
        method: 'PUT',
        headers: {
          'Content-Type': contentType,
          'Content-Length': String(buffer.length),
        },
        body: buffer as any,
        signal: AbortSignal.timeout(UPLOAD_TIMEOUT_MS),
      });

      if (putRes.ok) {
        return true;
      }

      // Method 2: Multipart Form-Data POST (form field 'file')
      const formData = new FormData();
      const blob = new Blob([buffer as any], { type: contentType });
      formData.append('file', blob, cleanPath);

      const postRes = await fetch(targetUrl, {
        method: 'POST',
        body: formData,
        signal: AbortSignal.timeout(UPLOAD_TIMEOUT_MS),
      });

      if (postRes.ok) {
        return true;
      }

      const errText = await postRes.text().catch(() => '');
      this.logger.error(`SeaweedFS upload failed (${putRes.status} PUT, ${postRes.status} POST): ${errText}`);
      throw new Error(`SeaweedFS upload failed with status ${postRes.status}: ${errText}`);
    } catch (err: any) {
      this.logger.error(`Error uploading blob to SeaweedFS (${cleanPath}): ${err.message}`);
      throw err;
    }
  }

  /**
   * Streams a Node Readable directly to SeaweedFS Filer via HTTP PUT without
   * buffering the entire file into Node.js V8 heap memory.
   */
  async uploadStream(
    blobPath: string,
    stream: Readable,
    contentType: string = 'application/octet-stream',
    contentLength?: number
  ): Promise<boolean> {
    const cleanPath = this.sanitizeBlobPath(blobPath);
    if (!cleanPath) {
      throw new Error('Invalid SeaweedFS blob path');
    }
    const targetUrl = `${this.filerUrl}/blobs/${cleanPath}`;

    try {
      const headers: Record<string, string> = {
        'Content-Type': contentType,
      };
      if (typeof contentLength === 'number' && contentLength >= 0) {
        headers['Content-Length'] = String(contentLength);
      }

      const putRes = await fetch(targetUrl, {
        method: 'PUT',
        headers,
        body: Readable.toWeb(stream) as any,
        duplex: 'half',
        signal: AbortSignal.timeout(UPLOAD_TIMEOUT_MS),
      } as any);

      if (putRes.ok) {
        return true;
      }

      const errText = await putRes.text().catch(() => '');
      this.logger.error(`SeaweedFS stream upload failed (${putRes.status}): ${errText}`);
      throw new Error(`SeaweedFS stream upload failed with status ${putRes.status}: ${errText}`);
    } catch (err: any) {
      this.logger.error(`Error streaming blob to SeaweedFS (${cleanPath}): ${err.message}`);
      throw err;
    }
  }

  /**
   * Retrieves raw bytes from SeaweedFS Filer.
   */
  async getBlob(blobPath: string): Promise<ArrayBuffer | null> {
    try {
      const cleanPath = this.sanitizeBlobPath(blobPath);
      if (!cleanPath) return null;
      const targetUrl = `${this.filerUrl}/blobs/${cleanPath}`;
      const res = await fetch(targetUrl, {
        signal: AbortSignal.timeout(UPLOAD_TIMEOUT_MS),
      });
      if (!res.ok) return null;
      return await res.arrayBuffer();
    } catch (err: any) {
      this.logger.error(`Error fetching blob from SeaweedFS (${blobPath}): ${err.message}`);
      return null;
    }
  }

  /**
   * Streams a blob directly from SeaweedFS to the Express client response.
   * Supports HTTP 206 Partial Content (Range requests) for video scrubbing & audio streaming,
   * as well as Content-Length, ETag, and Cache-Control headers.
   */
  async streamBlob(
    blobPath: string,
    req: Request,
    res: Response,
    fallbackMime: string = 'application/octet-stream'
  ): Promise<boolean> {
    try {
      const cleanPath = this.sanitizeBlobPath(blobPath);
      if (!cleanPath) {
        return false;
      }
      const targetUrl = `${this.filerUrl}/blobs/${cleanPath}`;

      const forwardHeaders: Record<string, string> = {};
      if (req.headers.range) {
        forwardHeaders['Range'] = req.headers.range as string;
      }

      const upstream = await fetch(targetUrl, {
        headers: forwardHeaders,
        signal: AbortSignal.timeout(STREAM_HEADERS_TIMEOUT_MS),
      });

      if (!upstream.ok) {
        return false;
      }

      // Set response status (200 OK or 206 Partial Content)
      res.status(upstream.status);

      // Forward relevant headers from SeaweedFS (neutralizing unsafe active browser MIME types)
      const headerKeys = [
        'content-type',
        'content-length',
        'content-range',
        'accept-ranges',
        'etag',
        'last-modified',
      ];
      for (const [key, value] of upstream.headers.entries()) {
        const lowerKey = key.toLowerCase();
        if (headerKeys.includes(lowerKey)) {
          if (lowerKey === 'content-type' && this.isUnsafeInlineMime(value)) {
            res.setHeader('Content-Type', 'application/octet-stream');
            if (!res.getHeader('content-disposition')) {
              res.setHeader('Content-Disposition', 'attachment');
            }
          } else {
            res.setHeader(key, value);
          }
        }
      }

      if (!res.getHeader('content-type')) {
        const safeFallback = this.isUnsafeInlineMime(fallbackMime)
          ? 'application/octet-stream'
          : fallbackMime;
        res.setHeader('Content-Type', safeFallback);
        if (safeFallback === 'application/octet-stream' && this.isUnsafeInlineMime(fallbackMime)) {
          if (!res.getHeader('content-disposition')) {
            res.setHeader('Content-Disposition', 'attachment');
          }
        }
      }
      if (!res.getHeader('accept-ranges')) {
        res.setHeader('Accept-Ranges', 'bytes');
      }

      res.setHeader('X-Content-Type-Options', 'nosniff');
      res.setHeader('Content-Security-Policy', "default-src 'none'; sandbox");
      res.setHeader('Cache-Control', 'public, max-age=86400');
      res.setHeader('Access-Control-Allow-Origin', '*');
      res.setHeader('Cross-Origin-Resource-Policy', 'cross-origin');

      if (upstream.body) {
        pipeStreamSafely(Readable.fromWeb(upstream.body as any), res, this.logger, cleanPath);
      } else {
        res.end();
      }

      return true;
    } catch (err: any) {
      this.logger.error(`Error streaming blob from SeaweedFS (${blobPath}): ${err.message}`);
      return false;
    }
  }

  /**
   * Deletes a blob from SeaweedFS Filer.
   */
  async deleteBlob(blobPath: string): Promise<boolean> {
    try {
      const cleanPath = this.sanitizeBlobPath(blobPath);
      if (!cleanPath) return false;
      const targetUrl = `${this.filerUrl}/blobs/${cleanPath}`;
      const res = await fetch(targetUrl, {
        method: 'DELETE',
        signal: AbortSignal.timeout(META_TIMEOUT_MS),
      });
      return res.ok;
    } catch (err: any) {
      this.logger.error(`Error deleting blob from SeaweedFS (${blobPath}): ${err.message}`);
      return false;
    }
  }

  /**
   * Checks if a blob exists in SeaweedFS.
   */
  async hasBlob(blobPath: string): Promise<boolean> {
    try {
      const cleanPath = this.sanitizeBlobPath(blobPath);
      if (!cleanPath) return false;
      const targetUrl = `${this.filerUrl}/blobs/${cleanPath}`;
      const res = await fetch(targetUrl, {
        method: 'HEAD',
        signal: AbortSignal.timeout(META_TIMEOUT_MS),
      });
      return res.ok;
    } catch (_) {
      return false;
    }
  }
}

