import * as crypto from 'crypto';
import { RedisService } from '../../infrastructure/redis/redis.service';

const inProcessPairLocks = new Map<string, Promise<void>>();

const RELEASE_LOCK_LUA = `
if redis.call("get", KEYS[1]) == ARGV[1] then
  return redis.call("del", KEYS[1])
else
  return 0
end
`;

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Serializes creation of a PERSONAL conversation for a canonical (userA, userB) pair.
 * Combines an in-process mutex queue with a short-lived Redis SET NX PX distributed lock
 * so two concurrent requests (e.g. both users tapping chat at the same instant, or double-tap)
 * can never create duplicate 1-on-1 rooms.
 */
export async function withPersonalConvLock<T>(
  redis: RedisService | undefined,
  userA: string,
  userB: string,
  fn: () => Promise<T>,
  ttlMs = 5000
): Promise<T> {
  const [first, second] = userA < userB ? [userA, userB] : [userB, userA];
  const pairKey = `${first}:${second}`;
  const redisLockKey = `lock:conv:personal:${pairKey}`;

  // 1. In-process mutex serialization (also protects single-node & Redis-offline fallback)
  const prev = inProcessPairLocks.get(pairKey) ?? Promise.resolve();
  let releaseInProcess!: () => void;
  const current = new Promise<void>((resolve) => {
    releaseInProcess = resolve;
  });
  const chained = prev.then(() => current);
  inProcessPairLocks.set(pairKey, chained);

  await prev;

  let acquiredRedisLock = false;
  const lockToken = crypto.randomBytes(12).toString('hex');
  const client = typeof redis?.getClient === 'function' ? redis.getClient() : undefined;

  try {
    // 2. Best-effort distributed Redis lock across replicas (up to ~1.5s wait)
    if (client && client.status === 'ready' && typeof (client as any).set === 'function') {
      const deadline = Date.now() + 1500;
      while (Date.now() < deadline) {
        try {
          const res = await (client as any).set(redisLockKey, lockToken, 'PX', ttlMs, 'NX');
          if (res === 'OK') {
            acquiredRedisLock = true;
            break;
          }
        } catch {
          break;
        }
        await sleep(30 + Math.floor(Math.random() * 40));
      }
    }

    return await fn();
  } finally {
    if (acquiredRedisLock && client) {
      try {
        if (typeof (client as any).eval === 'function') {
          await (client as any).eval(RELEASE_LOCK_LUA, 1, redisLockKey, lockToken);
        } else if (typeof (client as any).del === 'function') {
          await (client as any).del(redisLockKey);
        }
      } catch {}
    }
    releaseInProcess();
    if (inProcessPairLocks.get(pairKey) === chained) {
      inProcessPairLocks.delete(pairKey);
    }
  }
}
