import { Logger } from '@nestjs/common';
import { Request, Response, NextFunction } from 'express';
import { monitorEventLoopDelay, IntervalHistogram } from 'perf_hooks';
import * as v8 from 'v8';

export interface OverloadProtectionOptions {
  /** Shed non-critical HTTP traffic when V8 heap ratio exceeds this (default: 0.85 = 85%). */
  maxHeapRatio?: number;
  /** Consider memory critically exhausted above this ratio (default: 0.92 = 92%). */
  criticalHeapRatio?: number;
  /** Shed non-critical HTTP traffic when event-loop p95/mean lag exceeds this ms (default: 500ms). */
  maxEventLoopLagMs?: number;
  /** Critical event-loop freeze threshold in ms (default: 2000ms). */
  criticalEventLoopLagMs?: number;
  /** Sustained critical duration before triggering self-healing restart (default: 30_000ms). */
  criticalDurationMs?: number;
  /** Sampling interval in ms (default: 2_000ms). */
  checkIntervalMs?: number;
  /** Optional custom memory/lag sampler (useful for deterministic unit tests). */
  sampleMetrics?: () => { heapUsed: number; heapLimit: number; rss: number; eventLoopLagMs: number };
  /** Callback fired once when sustained critical overload requires self-healing restart. */
  onFatalOverload?: (snapshot: OverloadMetricsSnapshot) => void;
  logger?: Logger;
}

export interface OverloadMetricsSnapshot {
  overloaded: boolean;
  critical: boolean;
  heapUsedMb: number;
  heapLimitMb: number;
  rssMb: number;
  heapRatio: number;
  eventLoopLagMs: number;
  criticalSinceMs: number | null;
  shedCount: number;
}

/**
 * Process-wide singleton reference so HealthController can surface live overload metrics
 * without extra DI wiring.
 */
let activeOverloadGuard: OverloadProtectionGuard | null = null;

export function getActiveOverloadMetrics(): OverloadMetricsSnapshot | null {
  return activeOverloadGuard ? activeOverloadGuard.getSnapshot() : null;
}

export class OverloadProtectionGuard {
  private readonly logger: Logger;
  private readonly maxHeapRatio: number;
  private readonly criticalHeapRatio: number;
  private readonly maxEventLoopLagMs: number;
  private readonly criticalEventLoopLagMs: number;
  private readonly criticalDurationMs: number;
  private readonly checkIntervalMs: number;
  private readonly sampleMetricsFn: () => {
    heapUsed: number;
    heapLimit: number;
    rss: number;
    eventLoopLagMs: number;
  };
  private readonly onFatalOverload?: (snapshot: OverloadMetricsSnapshot) => void;

  private histogram?: IntervalHistogram;
  private timer?: NodeJS.Timeout;

  private overloaded = false;
  private critical = false;
  private heapUsed = 0;
  private heapLimit = 1;
  private rss = 0;
  private heapRatio = 0;
  private eventLoopLagMs = 0;
  private criticalSinceMs: number | null = null;
  private fatalTriggered = false;
  private shedCount = 0;
  private lastWarnAt = 0;

  constructor(options: OverloadProtectionOptions = {}) {
    this.logger = options.logger ?? new Logger('OverloadProtection');
    this.maxHeapRatio = options.maxHeapRatio ?? 0.85;
    this.criticalHeapRatio = options.criticalHeapRatio ?? 0.92;
    this.maxEventLoopLagMs = options.maxEventLoopLagMs ?? 500;
    this.criticalEventLoopLagMs = options.criticalEventLoopLagMs ?? 2000;
    this.criticalDurationMs = options.criticalDurationMs ?? 30_000;
    this.checkIntervalMs = options.checkIntervalMs ?? 2_000;
    this.onFatalOverload = options.onFatalOverload;

    if (options.sampleMetrics) {
      this.sampleMetricsFn = options.sampleMetrics;
    } else {
      this.histogram = monitorEventLoopDelay({ resolution: 20 });
      this.histogram.enable();
      this.sampleMetricsFn = () => {
        const mem = process.memoryUsage();
        const heapStats = v8.getHeapStatistics();
        const rawP95Ns = this.histogram ? this.histogram.percentile(95) : 0;
        const lagMs = Number.isFinite(rawP95Ns) && rawP95Ns > 0 ? Math.round(rawP95Ns / 1e6) : 0;
        this.histogram?.reset();
        return {
          heapUsed: mem.heapUsed,
          heapLimit: heapStats.heap_size_limit || 512 * 1024 * 1024,
          rss: mem.rss,
          eventLoopLagMs: lagMs,
        };
      };
    }
  }

  start(): void {
    activeOverloadGuard = this;
    this.evaluateSample(Date.now());
    this.timer = setInterval(() => {
      this.evaluateSample(Date.now());
    }, this.checkIntervalMs);
    if (typeof (this.timer as any).unref === 'function') {
      (this.timer as any).unref();
    }
  }

  stop(): void {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = undefined;
    }
    this.histogram?.disable();
    if (activeOverloadGuard === this) {
      activeOverloadGuard = null;
    }
  }

  /**
   * Samples heap usage & event-loop lag, updates load-shedding flags,
   * and triggers self-healing graceful drain if critical state persists >= criticalDurationMs.
   */
  evaluateSample(nowMs: number = Date.now()): OverloadMetricsSnapshot {
    const sample = this.sampleMetricsFn();
    this.heapUsed = sample.heapUsed;
    this.heapLimit = Math.max(1, sample.heapLimit);
    this.rss = sample.rss;
    this.heapRatio = this.heapUsed / this.heapLimit;
    this.eventLoopLagMs = sample.eventLoopLagMs;

    const isOverloadedNow =
      this.heapRatio >= this.maxHeapRatio || this.eventLoopLagMs >= this.maxEventLoopLagMs;
    const isCriticalNow =
      this.heapRatio >= this.criticalHeapRatio ||
      this.eventLoopLagMs >= this.criticalEventLoopLagMs;

    this.overloaded = isOverloadedNow;
    this.critical = isCriticalNow;

    if (isOverloadedNow && nowMs - this.lastWarnAt > 10_000) {
      this.lastWarnAt = nowMs;
      this.logger.warn(
        `Server under heavy load — shedding non-critical HTTP traffic (heap=${(this.heapRatio * 100).toFixed(1)}%, rss=${Math.round(this.rss / 1048576)}MB, eventLoopLag=${this.eventLoopLagMs}ms)`
      );
    }

    if (isCriticalNow) {
      if (this.criticalSinceMs === null) {
        this.criticalSinceMs = nowMs;
      } else if (
        !this.fatalTriggered &&
        nowMs - this.criticalSinceMs >= this.criticalDurationMs
      ) {
        this.fatalTriggered = true;
        const snapshot = this.getSnapshot();
        this.logger.error(
          `Self-Watchdog triggered: sustained critical load for ${Math.round((nowMs - this.criticalSinceMs) / 1000)}s (heap=${(snapshot.heapRatio * 100).toFixed(1)}%, rss=${snapshot.rssMb}MB, lag=${snapshot.eventLoopLagMs}ms). Initiating graceful drain & self-heal restart.`
        );
        this.onFatalOverload?.(snapshot);
      }
    } else {
      this.criticalSinceMs = null;
    }

    return this.getSnapshot();
  }

  getSnapshot(): OverloadMetricsSnapshot {
    return {
      overloaded: this.overloaded,
      critical: this.critical,
      heapUsedMb: Math.round(this.heapUsed / 1048576),
      heapLimitMb: Math.round(this.heapLimit / 1048576),
      rssMb: Math.round(this.rss / 1048576),
      heapRatio: Number(this.heapRatio.toFixed(4)),
      eventLoopLagMs: this.eventLoopLagMs,
      criticalSinceMs: this.criticalSinceMs,
      shedCount: this.shedCount,
    };
  }

  /**
   * Express middleware: O(1) boolean check per request.
   * Always allows `/health` through; sheds non-critical HTTP requests with 503 + Retry-After
   * while overloaded so GC can reclaim memory before kernel OOM-kill happens.
   */
  middleware() {
    return (req: Request, res: Response, next: NextFunction) => {
      if (!this.overloaded) {
        return next();
      }

      const reqPath = req.path || req.url || '';
      if (reqPath === '/health' || reqPath.startsWith('/health?')) {
        return next();
      }

      this.shedCount += 1;
      const retryAfterSec = 4 + Math.floor(Math.random() * 4); // 4–7s jitter
      res.setHeader('Retry-After', String(retryAfterSec));
      return res.status(503).json({
        statusCode: 503,
        error: 'SERVICE_OVERLOADED',
        message: 'Server sedang sangat sibuk, silakan coba beberapa detik lagi',
        retryAfterSeconds: retryAfterSec,
      });
    };
  }
}
