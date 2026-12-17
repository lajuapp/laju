import { Logger } from '@nestjs/common';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

const TMP_PREFIXES = ['laju-up-', 'laju-st-'];
const MAX_AGE_MS = 60 * 60 * 1000; // 1 hour
const SWEEP_INTERVAL_MS = 30 * 60 * 1000; // every 30 minutes

/**
 * Removes orphaned LAJU temporary upload files from os.tmpdir() (e.g. left over if the
 * container died mid-upload) so /tmp never fills up container disk space.
 */
export function startTmpUploadCleanup(logger?: Logger): NodeJS.Timeout {
  const sweep = async () => {
    try {
      const tmpDir = os.tmpdir();
      const entries = await fs.promises.readdir(tmpDir);
      const cutoff = Date.now() - MAX_AGE_MS;
      let removed = 0;

      for (const name of entries) {
        if (!TMP_PREFIXES.some((p) => name.startsWith(p))) continue;
        const fullPath = path.join(tmpDir, name);
        try {
          const stat = await fs.promises.stat(fullPath);
          if (stat.isFile() && stat.mtimeMs < cutoff) {
            await fs.promises.unlink(fullPath);
            removed++;
          }
        } catch (_) {}
      }

      if (removed > 0) {
        logger?.log(`Cleaned up ${removed} orphaned temporary upload file(s) from ${tmpDir}`);
      }
    } catch (err: any) {
      logger?.warn(`Tmp upload cleanup warning: ${err?.message || err}`);
    }
  };

  // Run once on startup and periodically afterward
  sweep().catch(() => {});
  const timer = setInterval(() => {
    sweep().catch(() => {});
  }, SWEEP_INTERVAL_MS);
  if (typeof (timer as any).unref === 'function') {
    (timer as any).unref();
  }
  return timer;
}
