import { NestFactory } from '@nestjs/core';
import { ValidationPipe, Logger } from '@nestjs/common';
import { json, urlencoded } from 'express';
import { WsAdapter } from '@nestjs/platform-ws';
import { AppModule } from './app.module';
import { AllExceptionsFilter } from './common/filters/all-exceptions.filter';
import { createRateLimitMiddleware } from './common/middleware/rate-limit.middleware';
import { OverloadProtectionGuard } from './common/middleware/overload-protection.middleware';
import { startTmpUploadCleanup } from './common/utils/tmp-cleanup';

async function bootstrap() {
  const logger = new Logger('Bootstrap');
  let appRef: any = null;
  let isShuttingDown = false;

  const triggerSelfHealExit = (reason: string) => {
    if (isShuttingDown) return;
    isShuttingDown = true;
    logger.error(`Initiating self-healing graceful drain (${reason})...`);

    const forceExitTimer = setTimeout(() => {
      logger.error('Graceful drain timed out (5s) — forcing exit(1) for Docker auto-restart');
      process.exit(1);
    }, 5_000);
    if (typeof (forceExitTimer as any).unref === 'function') {
      (forceExitTimer as any).unref();
    }

    if (appRef) {
      Promise.resolve(appRef.close())
        .catch(() => {})
        .finally(() => process.exit(1));
    } else {
      process.exit(1);
    }
  };

  // Process-level crash guards:
  // - Log unhandled rejections safely without dropping healthy traffic
  // - On fatal uncaughtException, gracefully drain and exit(1) so Docker restarts a clean process
  process.on('unhandledRejection', (reason: any) => {
    logger.error(`Unhandled Promise Rejection: ${reason?.stack || reason}`);
  });
  process.on('uncaughtException', (err: any) => {
    logger.error(`Uncaught Exception: ${err?.stack || err}`);
    triggerSelfHealExit('uncaughtException');
  });

  const app = await NestFactory.create(AppModule);
  appRef = app;

  app.enableShutdownHooks();

  // Disable X-Powered-By header and set baseline API security headers
  const expressInstance = app.getHttpAdapter().getInstance?.();
  if (typeof expressInstance?.disable === 'function') {
    expressInstance.disable('x-powered-by');
  }
  app.use((_req: any, res: any, next: any) => {
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('X-Frame-Options', 'DENY');
    res.setHeader('Referrer-Policy', 'no-referrer');
    next();
  });

  app.useWebSocketAdapter(new WsAdapter(app));

  // Overload protection + Self-Watchdog:
  // Sheds non-critical HTTP traffic with 503 + Retry-After before hitting OOM (heap > 85% or lag > 500ms),
  // and triggers self-healing graceful restart if critical state persists > 30s.
  const overloadGuard = new OverloadProtectionGuard({
    maxHeapRatio: 0.85,
    criticalHeapRatio: 0.92,
    maxEventLoopLagMs: 500,
    criticalEventLoopLagMs: 2000,
    criticalDurationMs: 30_000,
    onFatalOverload: () => triggerSelfHealExit('sustained critical memory/event-loop overload'),
    logger,
  });
  overloadGuard.start();
  app.use(overloadGuard.middleware());

  // Cap JSON/URL-encoded body size to prevent V8 heap OOM spikes;
  // large media & APK uploads use streaming multipart/form-data instead.
  app.use(json({ limit: '25mb' }));
  app.use(urlencoded({ extended: true, limit: '25mb' }));

  // Protect auth, upload, and API routes against request floods
  app.use(createRateLimitMiddleware());

  app.useGlobalFilters(new AllExceptionsFilter());

  const configuredCorsOrigins = (process.env.CORS_ORIGINS || '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);

  const isAllowedCorsOrigin = (origin: string): boolean => {
    if (configuredCorsOrigins.includes('*') || configuredCorsOrigins.includes(origin)) {
      return true;
    }
    try {
      const parsed = new URL(origin);
      const host = parsed.hostname.toLowerCase();
      if (host === 'laju.chat' || host.endsWith('.laju.chat')) {
        return parsed.protocol === 'https:';
      }
      if (host === 'localhost' || host === '127.0.0.1' || host === '::1') {
        return parsed.protocol === 'http:' || parsed.protocol === 'https:';
      }
    } catch {
      return false;
    }
    return false;
  };

  app.enableCors({
    origin: (origin, callback) => {
      // Requests with no Origin (mobile apps, curl, server-to-server) are allowed;
      // browser cross-origin credentialed requests must match the allowlist.
      if (!origin || isAllowedCorsOrigin(origin)) {
        return callback(null, true);
      }
      return callback(null, false);
    },
    credentials: true,
    methods: ['GET', 'HEAD', 'PUT', 'PATCH', 'POST', 'DELETE', 'OPTIONS'],
    allowedHeaders: [
      'Origin',
      'X-Requested-With',
      'Content-Type',
      'Accept',
      'Authorization',
      'x-laju-api-key',
      'x-admin-token',
      'x-device-id',
    ],
  });

  app.useGlobalPipes(
    new ValidationPipe({
      whitelist: true,
      transform: true,
      forbidNonWhitelisted: true
    })
  );

  // Clean up any orphaned temporary upload files in /tmp
  startTmpUploadCleanup(logger);

  const port = process.env.PORT || 3000;
  const httpServer = await app.listen(port, '0.0.0.0');

  // Harden HTTP server socket timeouts against slowloris / half-open connections
  if (httpServer) {
    httpServer.keepAliveTimeout = 65_000;
    httpServer.headersTimeout = 66_000;
    httpServer.requestTimeout = 120_000;
  }

  logger.log(`Secure Messenger API server running on 0.0.0.0:${port}`);
}

bootstrap();
