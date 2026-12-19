import {
  Controller,
  Get,
  Post,
  Patch,
  Delete,
  Param,
  Body,
  Query,
  UseGuards,
} from '@nestjs/common';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';
import { GroupPlansService } from './group-plans.service';
import {
  PinMessageDto,
  CreateGroupPlanDto,
  VotePollDto,
  AddChecklistItemDto,
  UpdateChecklistItemDto,
  EventRsvpDto,
  UpdateSplitStatusDto,
  CloseGroupPlanDto,
  ConvertPollToEventDto,
} from './dto/group-plans.dto';

@Controller('conversations/:conversationId')
@UseGuards(JwtAuthGuard)
export class GroupPlansController {
  constructor(private readonly groupPlansService: GroupPlansService) {}

  // ── Pinned Messages ──

  @Get('pins')
  listPins(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string
  ) {
    return this.groupPlansService.listPins(userId, conversationId);
  }

  @Post('pins')
  pinMessage(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Body() dto: PinMessageDto
  ) {
    return this.groupPlansService.pinMessage(userId, conversationId, dto.messageId);
  }

  @Delete('pins/:messageId')
  unpinMessage(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('messageId') messageId: string
  ) {
    return this.groupPlansService.unpinMessage(userId, conversationId, messageId);
  }

  // ── Group Plans (Poll, Checklist, Event, Split Bill) ──

  @Get('plans')
  listPlans(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Query('type') type?: string,
    @Query('status') status?: string
  ) {
    return this.groupPlansService.listPlans(userId, conversationId, type, status);
  }

  @Get('plans/:planId')
  getPlan(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string
  ) {
    return this.groupPlansService.getPlan(userId, conversationId, planId);
  }

  @Post('plans')
  createPlan(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Param('conversationId') conversationId: string,
    @Body() dto: CreateGroupPlanDto
  ) {
    return this.groupPlansService.createPlan(userId, deviceId, conversationId, dto);
  }

  @Post('plans/:planId/vote')
  votePoll(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Body() dto: VotePollDto
  ) {
    return this.groupPlansService.votePoll(userId, conversationId, planId, dto);
  }

  @Post('plans/:planId/items')
  addChecklistItem(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Body() dto: AddChecklistItemDto
  ) {
    return this.groupPlansService.addChecklistItem(userId, conversationId, planId, dto);
  }

  @Patch('plans/:planId/items/:itemId')
  updateChecklistItem(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Param('itemId') itemId: string,
    @Body() dto: UpdateChecklistItemDto
  ) {
    return this.groupPlansService.updateChecklistItem(userId, conversationId, planId, itemId, dto);
  }

  @Delete('plans/:planId/items/:itemId')
  deleteChecklistItem(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Param('itemId') itemId: string
  ) {
    return this.groupPlansService.deleteChecklistItem(userId, conversationId, planId, itemId);
  }

  @Post('plans/:planId/rsvp')
  rsvpEvent(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Body() dto: EventRsvpDto
  ) {
    return this.groupPlansService.rsvpEvent(userId, conversationId, planId, dto);
  }

  @Post('plans/:planId/split-status')
  updateSplitStatus(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Body() dto: UpdateSplitStatusDto
  ) {
    return this.groupPlansService.updateSplitStatus(userId, conversationId, planId, dto);
  }

  @Patch('plans/:planId/close')
  closePlan(
    @CurrentUser('userId') userId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Body() dto: CloseGroupPlanDto
  ) {
    return this.groupPlansService.closePlan(userId, conversationId, planId, dto);
  }

  @Post('plans/:planId/convert-to-event')
  convertPollToEvent(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Param('conversationId') conversationId: string,
    @Param('planId') planId: string,
    @Body() dto: ConvertPollToEventDto
  ) {
    return this.groupPlansService.convertPollToEvent(userId, deviceId, conversationId, planId, dto);
  }
}
