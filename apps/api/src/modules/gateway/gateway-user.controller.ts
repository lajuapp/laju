import { Controller, Get, Post, Delete, Param, Body, UseGuards } from '@nestjs/common';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';
import { GatewayService } from './gateway.service';
import { ConfirmConnectSessionDto, RespondAuthChallengeDto } from './dto/gateway.dto';

@Controller('gateway')
@UseGuards(JwtAuthGuard)
export class GatewayUserController {
  constructor(private readonly gatewayService: GatewayService) {}

  @Get('verify-inbox')
  getVerifyInbox(@CurrentUser('userId') userId: string) {
    return this.gatewayService.getVerifyInbox(userId);
  }

  @Post('otp/:requestId/ack')
  ackOtpDelivery(
    @CurrentUser('userId') userId: string,
    @Param('requestId') requestId: string
  ) {
    return this.gatewayService.ackOtpDelivery(userId, requestId);
  }

  @Get('connect/preview/:sessionToken')
  previewConnectSession(@Param('sessionToken') sessionToken: string) {
    return this.gatewayService.previewConnectSession(sessionToken);
  }

  @Post('connect/confirm')
  confirmConnectSession(
    @CurrentUser('userId') userId: string,
    @Body() dto: ConfirmConnectSessionDto
  ) {
    return this.gatewayService.confirmConnectSession(userId, dto.sessionToken);
  }

  @Post('challenge/:requestId/respond')
  respondToAuthChallenge(
    @CurrentUser('userId') userId: string,
    @Param('requestId') requestId: string,
    @Body() dto: RespondAuthChallengeDto
  ) {
    return this.gatewayService.respondToAuthChallenge(userId, requestId, dto);
  }

  @Get('connected-apps')
  listConnectedApps(@CurrentUser('userId') userId: string) {
    return this.gatewayService.listConnectedApps(userId);
  }

  @Post('connected-apps/:appId/block')
  blockApp(@CurrentUser('userId') userId: string, @Param('appId') appId: string) {
    return this.gatewayService.setUserAppBlockStatus(userId, appId, true);
  }

  @Post('connected-apps/:appId/unblock')
  unblockApp(@CurrentUser('userId') userId: string, @Param('appId') appId: string) {
    return this.gatewayService.setUserAppBlockStatus(userId, appId, false);
  }

  @Delete('connected-apps/:appId')
  revokeAppLink(@CurrentUser('userId') userId: string, @Param('appId') appId: string) {
    return this.gatewayService.revokeUserAppLink(userId, appId);
  }
}
