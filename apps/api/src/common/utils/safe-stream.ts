import { Logger } from '@nestjs/common';
import { Response } from 'express';
import { Readable } from 'stream';

/**
 * Safely pipes a Readable stream to an Express HTTP Response:
 * - Prevents unhandled 'error' events from crashing the Node.js process.
 * - Destroys the upstream/file stream immediately if the client aborts the connection,
 *   preventing file-descriptor (EMFILE) and socket leaks.
 */
export function pipeStreamSafely(
  stream: Readable,
  res: Response,
  logger?: Logger,
  context: string = 'stream'
): void {
  let cleaned = false;
  const cleanup = () => {
    if (cleaned) return;
    cleaned = true;
    if (!stream.destroyed) {
      stream.destroy();
    }
  };

  stream.on('error', (err: any) => {
    logger?.warn(`Stream read error (${context}): ${err?.message || err}`);
    cleanup();
    if (!res.headersSent) {
      res.status(502).json({ error: 'Media stream interrupted' });
    } else if (!res.writableEnded) {
      res.end();
    }
  });

  res.on('close', cleanup);
  res.on('error', cleanup);

  stream.pipe(res);
}
