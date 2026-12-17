import {
  Controller,
  Get,
  Post,
  Patch,
  Delete,
  Body,
  Param,
  Query,
  UseGuards
} from '@nestjs/common';
import { ConversationsService } from './conversations.service';
import {
  CreateConversationDto,
  AddMemberDto,
  ChangeMemberRoleDto,
  UpdateConversationDto,
  UpdateConversationPreferencesDto,
  LiveLocationUpdateDto,
  DestructiveWipeDto,
  DeleteGroupDto
} from './dto/conversation.dto';

import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';

@Controller('conversations')
@UseGuards(JwtAuthGuard)
export class ConversationsController {
  constructor(private readonly conversationsService: ConversationsService) {}

  @Post()
  create(
    @CurrentUser('userId') userId: string,
    @Body() dto: CreateConversationDto
  ) {
    return this.conversationsService.createConversation(userId, dto);
  }

  @Get()
  list(@CurrentUser('userId') userId: string) {
    return this.conversationsService.listUserConversations(userId);
  }

  @Get(':id')
  get(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.getConversation(userId, conversationId);
  }

  @Patch(':id')
  update(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() dto: UpdateConversationDto
  ) {
    return this.conversationsService.updateConversation(userId, conversationId, dto);
  }

  @Post(':id/members')
  addMember(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() dto: AddMemberDto
  ) {
    return this.conversationsService.addMember(userId, conversationId, dto);
  }

  @Patch(':id/members/:targetUserId')
  changeMemberRole(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Param('targetUserId') targetUserId: string,
    @Body() dto: ChangeMemberRoleDto
  ) {
    return this.conversationsService.changeMemberRole(userId, conversationId, targetUserId, dto.role);
  }

  @Delete(':id/members/:targetUserId')
  removeMember(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Param('targetUserId') targetUserId: string
  ) {
    return this.conversationsService.removeMember(userId, conversationId, targetUserId);
  }

  @Post(':id/transfer-ownership')
  transferOwnership(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body('newOwnerUserId') newOwnerUserId: string
  ) {
    return this.conversationsService.transferOwnership(userId, conversationId, newOwnerUserId);
  }

  @Post(':id/leave')
  leave(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body('newOwnerUserId') newOwnerUserId?: string
  ) {
    return this.conversationsService.leaveGroup(userId, conversationId, newOwnerUserId);
  }

  @Delete(':id')
  delete(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.deleteConversation(userId, conversationId);
  }

  @Get(':id/messages')
  listMessages(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Query('limit') limit?: string,
    @Query('cursor') cursor?: string
  ) {
    return this.conversationsService.listMessages(userId, conversationId, limit, cursor);
  }

  @Post(':id/destructive-wipe')
  destructiveWipe(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() dto: DestructiveWipeDto
  ) {
    return this.conversationsService.destructiveWipe(userId, conversationId, dto.pin);
  }

  @Post(':id/delete-group')
  deleteGroup(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() dto: DeleteGroupDto
  ) {
    return this.conversationsService.deleteGroup(userId, conversationId, dto.pin);
  }


  @Post(':id/clear-for-me')
  clearForMe(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.clearChatForMe(userId, conversationId);
  }

  @Post(':id/clear-all')
  clearForAll(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.clearChatForAll(userId, conversationId);
  }

  @Post(':id/typing')
  setTyping(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() body: { isTyping: boolean }
  ) {
    return this.conversationsService.setTyping(userId, conversationId, !!body?.isTyping);
  }

  @Patch(':id/preferences')
  updatePreferences(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() dto: UpdateConversationPreferencesDto
  ) {
    return this.conversationsService.updateMemberPreferences(userId, conversationId, dto);
  }

  @Get(':id/invite-link')
  getInviteLink(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.getOrCreateInviteLink(userId, conversationId, false);
  }

  @Post(':id/invite-link')
  resetInviteLink(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.getOrCreateInviteLink(userId, conversationId, true);
  }

  @Post('join/:code')
  joinByInviteCode(
    @CurrentUser('userId') userId: string,
    @Param('code') code: string
  ) {
    return this.conversationsService.joinByInviteCode(userId, code);
  }

  @Get(':id/join-requests')
  listJoinRequests(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.listJoinRequests(userId, conversationId);
  }

  @Post(':id/join-requests/:requestId')
  reviewJoinRequest(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Param('requestId') requestId: string,
    @Body('action') action: 'APPROVE' | 'REJECT'
  ) {
    return this.conversationsService.reviewJoinRequest(userId, conversationId, requestId, action);
  }

  @Get(':id/live-location')
  listLiveLocations(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.conversationsService.listLiveLocations(userId, conversationId);
  }

  @Post(':id/live-location')
  upsertLiveLocation(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Body() dto: LiveLocationUpdateDto
  ) {
    return this.conversationsService.upsertLiveLocation(userId, conversationId, dto);
  }

  @Delete(':id/live-location/:messageId')
  stopLiveLocation(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string,
    @Param('messageId') messageId: string
  ) {
    return this.conversationsService.stopLiveLocation(userId, conversationId, messageId);
  }
}

