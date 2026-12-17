import { Module } from '@nestjs/common';
import { GatewayService } from './gateway.service';
import { ExternalAppGuard } from './external-app.guard';
import { WebhookDispatcherService } from './webhook-dispatcher.service';
import { GatewayExternalController } from './gateway-external.controller';
import { GatewayUserController } from './gateway-user.controller';
import { GatewayAdminController } from './gateway-admin.controller';

@Module({
  controllers: [
    GatewayExternalController,
    GatewayUserController,
    GatewayAdminController,
  ],
  providers: [GatewayService, ExternalAppGuard, WebhookDispatcherService],
  exports: [GatewayService],
})
export class GatewayModule {}
