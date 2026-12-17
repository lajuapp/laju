import {
  Controller,
  Get,
  Post,
  Patch,
  Delete,
  Body,
  Param,
  UseGuards,
  UseInterceptors,
  Req,
} from '@nestjs/common';
import { AdminAuthGuard } from '../../common/guards/admin-auth.guard';
import { RequirePermissions } from '../../common/decorators/permissions.decorator';
import { AdminAuditInterceptor } from '../../common/interceptors/admin-audit.interceptor';
import { AdminPermission } from '@secure-messenger/shared-types';
import { GatewayService } from './gateway.service';
import { CreateExternalAppDto, UpdateExternalAppDto } from './dto/gateway.dto';

@Controller('admin/gateway')
@UseGuards(AdminAuthGuard)
@RequirePermissions(AdminPermission.ADMIN_ROLE_MANAGE)
@UseInterceptors(AdminAuditInterceptor)
export class GatewayAdminController {
  constructor(private readonly gatewayService: GatewayService) {}

  @Get('stats')
  getGatewayStats() {
    return this.gatewayService.getGatewayStats();
  }

  @Get('apps')
  listApps() {
    return this.gatewayService.listExternalApps();
  }

  @Post('apps')
  createApp(@Body() dto: CreateExternalAppDto, @Req() req: any) {
    return this.gatewayService.createExternalApp(dto, req.admin?.adminId);
  }

  @Patch('apps/:id')
  updateApp(@Param('id') appId: string, @Body() dto: UpdateExternalAppDto) {
    return this.gatewayService.updateExternalApp(appId, dto);
  }

  @Post('apps/:id/rotate-key')
  rotateApiKey(@Param('id') appId: string) {
    return this.gatewayService.rotateExternalAppKey(appId);
  }

  @Post('apps/:id/rotate-webhook-secret')
  rotateWebhookSecret(@Param('id') appId: string) {
    return this.gatewayService.rotateWebhookSecret(appId);
  }

  @Post('apps/:id/test-webhook')
  testWebhook(@Param('id') appId: string) {
    return this.gatewayService.testExternalAppWebhook(appId);
  }

  @Delete('apps/:id')
  deleteApp(@Param('id') appId: string) {
    return this.gatewayService.deleteExternalApp(appId);
  }
}
