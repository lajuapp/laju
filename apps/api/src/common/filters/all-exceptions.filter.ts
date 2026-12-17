import {
  ExceptionFilter,
  Catch,
  ArgumentsHost,
  HttpException,
  HttpStatus,
  Logger,
} from '@nestjs/common';
import { Request, Response } from 'express';

/**
 * Global crash-safe exception filter:
 * - Maps Prisma database errors cleanly to 4xx/503 responses instead of raw 500s.
 * - Guards against ERR_HTTP_HEADERS_SENT when responses are already streaming.
 * - Logs unexpected 5xx failures cleanly without crashing the Node.js process.
 */
@Catch()
export class AllExceptionsFilter implements ExceptionFilter {
  private readonly logger = new Logger(AllExceptionsFilter.name);

  catch(exception: unknown, host: ArgumentsHost) {
    if (host.getType() !== 'http') {
      this.logger.error(`Non-HTTP exception: ${(exception as any)?.message || exception}`);
      return;
    }

    const ctx = host.switchToHttp();
    const response = ctx.getResponse<Response>();
    const request = ctx.getRequest<Request>();

    if (response.headersSent || response.writableEnded) {
      return;
    }

    if (exception instanceof HttpException) {
      const status = exception.getStatus();
      const resBody = exception.getResponse();
      if (typeof resBody === 'object' && resBody !== null) {
        response.status(status).json(resBody);
      } else {
        response.status(status).json({
          statusCode: status,
          message: String(resBody),
        });
      }
      return;
    }

    // Handle Express body-parser / multer payload errors
    const errAny = exception as any;
    if (errAny?.type === 'entity.too.large' || errAny?.code === 'LIMIT_FILE_SIZE') {
      response.status(HttpStatus.PAYLOAD_TOO_LARGE).json({
        statusCode: HttpStatus.PAYLOAD_TOO_LARGE,
        message: 'Ukuran berkas atau payload melebihi batas maksimum',
      });
      return;
    }
    if (errAny?.type === 'entity.parse.failed') {
      response.status(HttpStatus.BAD_REQUEST).json({
        statusCode: HttpStatus.BAD_REQUEST,
        message: 'Format JSON tidak valid',
      });
      return;
    }

    // Handle Prisma known error codes cleanly
    const prismaCode = typeof errAny?.code === 'string' ? errAny.code : '';
    if (prismaCode === 'P2002') {
      response.status(HttpStatus.CONFLICT).json({
        statusCode: HttpStatus.CONFLICT,
        message: 'Data duplikat terdeteksi',
      });
      return;
    }
    if (prismaCode === 'P2025') {
      response.status(HttpStatus.NOT_FOUND).json({
        statusCode: HttpStatus.NOT_FOUND,
        message: 'Data tidak ditemukan',
      });
      return;
    }
    if (prismaCode === 'P2003') {
      response.status(HttpStatus.BAD_REQUEST).json({
        statusCode: HttpStatus.BAD_REQUEST,
        message: 'Referensi relasi data tidak valid',
      });
      return;
    }
    if (prismaCode === 'P1001' || prismaCode === 'P1002' || prismaCode === 'P2024') {
      this.logger.error(`Database unavailable (${prismaCode}) on ${request.method} ${request.url}`);
      response.status(HttpStatus.SERVICE_UNAVAILABLE).json({
        statusCode: HttpStatus.SERVICE_UNAVAILABLE,
        message: 'Layanan database sedang sibuk, silakan coba beberapa saat lagi',
      });
      return;
    }

    this.logger.error(
      `Unhandled error on ${request.method} ${request.url}: ${errAny?.message || exception}`,
      errAny?.stack
    );

    response.status(HttpStatus.INTERNAL_SERVER_ERROR).json({
      statusCode: HttpStatus.INTERNAL_SERVER_ERROR,
      message: 'Terjadi kesalahan internal server',
    });
  }
}
