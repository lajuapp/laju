import { Injectable, OnModuleInit, OnModuleDestroy, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import Redis from 'ioredis';

export type RedisMessageCallback = (message: string) => void;

@Injectable()
export class RedisService implements OnModuleInit, OnModuleDestroy {
  private readonly logger = new Logger(RedisService.name);
  private client: Redis;
  private subscriber: Redis;

  private readonly channelListeners = new Map<string, Set<RedisMessageCallback>>();
  private readonly channelSubscribers = new Map<string, number>();
  private readonly subscribedInRedis = new Set<string>();
  private readonly channelOps = new Map<string, Promise<void>>();

  private initialized = false;

  constructor(private readonly configService: ConfigService) {}

  private ensureInitialized() {
    if (this.initialized) return;
    this.initialized = true;

    const redisUrl = this.configService.get<string>('REDIS_URL') || 'redis://localhost:6379';
    const retryStrategy = (times: number) => Math.min(times * 200, 5000);

    this.client = new Redis(redisUrl, {
      lazyConnect: true,
      maxRetriesPerRequest: 3,
      enableReadyCheck: true,
      retryStrategy,
    });
    this.subscriber = new Redis(redisUrl, {
      lazyConnect: true,
      // Subscriber connections must never throw MaxRetriesPerRequestError during reconnects
      maxRetriesPerRequest: null,
      enableReadyCheck: true,
      retryStrategy,
    });

    // Guard against Node.js EventEmitter defaultMaxListeners (10) warnings on ioredis Commander
    this.client.setMaxListeners(0);
    this.subscriber.setMaxListeners(0);

    // CRITICAL: Always attach error listeners on ioredis instances so a momentary Redis blip
    // or restart NEVER throws an unhandled 'error' event and crashes the Node.js process.
    let lastClientErrLog = 0;
    this.client.on('error', (err: any) => {
      const now = Date.now();
      if (now - lastClientErrLog > 5000) {
        lastClientErrLog = now;
        this.logger.warn(`Redis client error: ${err?.message || err}`);
      }
    });
    let lastSubErrLog = 0;
    this.subscriber.on('error', (err: any) => {
      const now = Date.now();
      if (now - lastSubErrLog > 5000) {
        lastSubErrLog = now;
        this.logger.warn(`Redis subscriber error: ${err?.message || err}`);
      }
    });

    // Single centralized message dispatcher across the entire subscriber lifecycle
    this.subscriber.on('message', (channel: string, message: string) => {
      const listeners = this.channelListeners.get(channel);
      if (listeners && listeners.size > 0) {
        for (const listener of listeners) {
          try {
            listener(message);
          } catch (err: any) {
            this.logger.error(`Error in Redis listener callback for ${channel}: ${err.message}`, err.stack);
          }
        }
      }
    });
  }

  onModuleInit() {
    this.ensureInitialized();
    this.client.connect().catch((err) => {
      this.logger.warn(`Redis client initial connect error: ${err.message}`);
    });
    this.subscriber.connect().catch((err) => {
      this.logger.warn(`Redis subscriber initial connect error: ${err.message}`);
    });
  }

  async onModuleDestroy() {
    this.channelListeners.clear();
    this.channelSubscribers.clear();
    this.subscribedInRedis.clear();
    this.channelOps.clear();
    await this.client?.quit();
    await this.subscriber?.quit();
  }

  getClient(): Redis {
    this.ensureInitialized();
    return this.client;
  }

  getSubscriber(): Redis {
    this.ensureInitialized();
    return this.subscriber;
  }

  async get(key: string): Promise<string | null> {
    return this.client.get(key);
  }

  async mget(keys: string[]): Promise<(string | null)[]> {
    if (!keys || keys.length === 0) return [];
    return this.client.mget(...keys);
  }

  async set(key: string, value: string, mode?: string, duration?: number): Promise<'OK' | null> {
    if (mode && duration) {
      return (this.client as any).set(key, value, mode, duration);
    }
    return this.client.set(key, value);
  }

  async del(key: string): Promise<number> {
    return this.client.del(key);
  }

  async publish(channel: string, message: string): Promise<number> {
    return this.client.publish(channel, message);
  }

  /**
   * Returns total active subscribers (both callback-based SSE/services and raw WS gateways)
   * on a Redis channel so one consumer unsubscribing never drops another consumer's subscription.
   */
  private getTotalChannelRefCount(channel: string): number {
    const listenerCount = this.channelListeners.get(channel)?.size || 0;
    const rawCount = this.channelSubscribers.get(channel) || 0;
    return listenerCount + rawCount;
  }

  /**
   * Serializes Redis SUBSCRIBE / UNSUBSCRIBE commands per channel and reconciles the
   * actual Redis state against the live ref-count so rapid disconnect/reconnect races
   * can never leave a channel silently unsubscribed while listeners are still active.
   */
  private syncChannelSubscription(channel: string): Promise<void> {
    const runSync = async () => {
      const shouldBeSubscribed = this.getTotalChannelRefCount(channel) > 0;
      const isSubscribed = this.subscribedInRedis.has(channel);

      if (shouldBeSubscribed && !isSubscribed) {
        try {
          await this.subscriber.subscribe(channel);
          this.subscribedInRedis.add(channel);
        } catch (err: any) {
          this.logger.warn(`Redis subscribe error for ${channel}: ${err.message}`);
        }
      } else if (!shouldBeSubscribed && isSubscribed) {
        try {
          await this.subscriber.unsubscribe(channel);
          this.subscribedInRedis.delete(channel);
        } catch (err: any) {
          this.logger.warn(`Redis unsubscribe error for ${channel}: ${err.message}`);
        }
      }
    };

    const existing = this.channelOps.get(channel);
    if (!existing) {
      const shouldBeSubscribed = this.getTotalChannelRefCount(channel) > 0;
      const isSubscribed = this.subscribedInRedis.has(channel);
      if (shouldBeSubscribed === isSubscribed) {
        return Promise.resolve();
      }
    }
    const next = existing ? existing.then(runSync, runSync) : runSync();
    this.channelOps.set(channel, next);
    next.finally(() => {
      if (this.channelOps.get(channel) === next) {
        this.channelOps.delete(channel);
      }
    });
    return next;
  }

  /**
   * Subscribe a callback to messages on a specific Redis channel.
   * Returns a cleanup function that automatically unsubscribes this callback.
   */
  async subscribe(channel: string, callback: RedisMessageCallback): Promise<() => void> {
    let listeners = this.channelListeners.get(channel);
    if (!listeners) {
      listeners = new Set();
      this.channelListeners.set(channel, listeners);
    }
    listeners.add(callback);

    await this.syncChannelSubscription(channel);

    return () => {
      this.unsubscribe(channel, callback).catch(() => {});
    };
  }

  /**
   * Unsubscribe a specific callback from a channel.
   * Only sends UNSUBSCRIBE to Redis when neither callback listeners nor raw channel subscribers remain.
   */
  async unsubscribe(channel: string, callback: RedisMessageCallback): Promise<void> {
    const listeners = this.channelListeners.get(channel);
    if (!listeners) return;

    listeners.delete(callback);
    if (listeners.size === 0) {
      this.channelListeners.delete(channel);
    }

    await this.syncChannelSubscription(channel);
  }

  async subscribeChannel(channel: string): Promise<void> {
    const current = this.channelSubscribers.get(channel) || 0;
    this.channelSubscribers.set(channel, current + 1);

    await this.syncChannelSubscription(channel);
  }

  async unsubscribeChannel(channel: string): Promise<void> {
    const current = this.channelSubscribers.get(channel) || 0;
    if (current <= 1) {
      this.channelSubscribers.delete(channel);
    } else {
      this.channelSubscribers.set(channel, current - 1);
    }

    await this.syncChannelSubscription(channel);
  }

  async ping(): Promise<string> {
    return this.client.ping();
  }
}
