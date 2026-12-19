import { Module } from '@nestjs/common';
import { GroupPlansController } from './group-plans.controller';
import { GroupPlansService } from './group-plans.service';
import { AuthenticationModule } from '../authentication/authentication.module';

@Module({
  imports: [AuthenticationModule],
  controllers: [GroupPlansController],
  providers: [GroupPlansService],
  exports: [GroupPlansService],
})
export class GroupPlansModule {}
