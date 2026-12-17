import { Controller, Post, Get, Body, Param, UseGuards, Req } from '@nestjs/common';
import { ExternalAppGuard } from './external-app.guard';
import { GatewayService } from './gateway.service';
import {
  SendExternalOtpDto,
  VerifyExternalOtpDto,
  CreateConnectSessionDto,
  SendAuthChallengeDto,
} from './dto/gateway.dto';

@Controller('v1/gateway')
@UseGuards(ExternalAppGuard)
export class GatewayExternalController {
  constructor(private readonly gatewayService: GatewayService) {}

  @Post('otp/send')
  sendOtp(@Req() req: any, @Body() dto: SendExternalOtpDto) {
    return this.gatewayService.sendOtp(req.externalApp, dto, req.clientIp);
  }

  @Post('otp/verify')
  verifyOtp(@Req() req: any, @Body() dto: VerifyExternalOtpDto) {
    return this.gatewayService.verifyOtp(req.externalApp, dto);
  }

  @Get('otp/:requestId')
  getOtpStatus(@Req() req: any, @Param('requestId') requestId: string) {
    return this.gatewayService.getOtpStatus(req.externalApp, requestId);
  }

  @Post('connect/session')
  createConnectSession(@Req() req: any, @Body() dto: CreateConnectSessionDto) {
    return this.gatewayService.createConnectSession(req.externalApp, dto);
  }

  @Get('connect/session/:sessionToken')
  getConnectSessionStatus(@Req() req: any, @Param('sessionToken') sessionToken: string) {
    return this.gatewayService.getConnectSessionStatus(req.externalApp, sessionToken);
  }

  @Post('auth/challenge')
  sendAuthChallenge(@Req() req: any, @Body() dto: SendAuthChallengeDto) {
    return this.gatewayService.sendAuthChallenge(req.externalApp, dto, req.clientIp);
  }

  @Get('auth/challenge/:requestId')
  getAuthChallengeStatus(@Req() req: any, @Param('requestId') requestId: string) {
    return this.gatewayService.getAuthChallengeStatus(req.externalApp, requestId);
  }
}
