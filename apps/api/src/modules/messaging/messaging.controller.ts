import {
  Controller,
  Get,
  Post,
  Patch,
  Delete,
  Param,
  Body,
  UseGuards
} from '@nestjs/common';
import { MessagingService } from './messaging.service';
import {
  SendMessageDto,
  ScheduleMessageDto,
  UpdateScheduledMessageDto,
  EditMessageDto,
  AddReactionDto,
  MarkReadBatchDto
} from './dto/message.dto';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { CurrentUser } from '../../common/decorators/current-user.decorator';

@Controller()
@UseGuards(JwtAuthGuard)
export class MessagingController {
  constructor(private readonly messagingService: MessagingService) {}

  @Post('conversations/:id/messages')
  sendMessage(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Param('id') conversationId: string,
    @Body() dto: SendMessageDto
  ) {
    return this.messagingService.sendMessage(userId, deviceId, conversationId, dto);
  }

  @Post('conversations/:id/scheduled-messages')
  scheduleMessage(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Param('id') conversationId: string,
    @Body() dto: ScheduleMessageDto
  ) {
    return this.messagingService.scheduleMessage(userId, deviceId, conversationId, dto);
  }

  @Get('conversations/:id/scheduled-messages')
  listScheduledMessages(
    @CurrentUser('userId') userId: string,
    @Param('id') conversationId: string
  ) {
    return this.messagingService.listScheduledMessages(userId, conversationId);
  }

  @Patch('scheduled-messages/:id')
  updateScheduledMessage(
    @CurrentUser('userId') userId: string,
    @Param('id') scheduledId: string,
    @Body() dto: UpdateScheduledMessageDto
  ) {
    return this.messagingService.updateScheduledMessage(userId, scheduledId, dto);
  }

  @Delete('scheduled-messages/:id')
  cancelScheduledMessage(
    @CurrentUser('userId') userId: string,
    @Param('id') scheduledId: string
  ) {
    return this.messagingService.cancelScheduledMessage(userId, scheduledId);
  }

  @Post('scheduled-messages/:id/send-now')
  sendScheduledMessageNow(
    @CurrentUser('userId') userId: string,
    @Param('id') scheduledId: string
  ) {
    return this.messagingService.sendScheduledMessageNow(userId, scheduledId);
  }

  @Delete('messages/:id')
  deleteMessage(
    @CurrentUser('userId') userId: string,
    @Param('id') messageId: string
  ) {
    return this.messagingService.deleteForEveryone(userId, messageId);
  }

  @Post('messages/:id/delete-for-me')
  deleteMessageForMe(
    @CurrentUser('userId') userId: string,
    @Param('id') messageId: string
  ) {
    return this.messagingService.deleteForMe(userId, messageId);
  }

  @Patch('messages/:id')
  editMessage(
    @CurrentUser('userId') userId: string,
    @Param('id') messageId: string,
    @Body() dto: EditMessageDto
  ) {
    return this.messagingService.editMessage(userId, messageId, dto.ciphertext);
  }

  @Post('messages/:id/reactions')
  addReaction(
    @CurrentUser('userId') userId: string,
    @Param('id') messageId: string,
    @Body() dto: AddReactionDto
  ) {
    return this.messagingService.addReaction(userId, messageId, dto.emoji);
  }

  @Delete('messages/:id/reactions/:emoji')
  removeReaction(
    @CurrentUser('userId') userId: string,
    @Param('id') messageId: string,
    @Param('emoji') emoji: string
  ) {
    return this.messagingService.removeReaction(userId, messageId, emoji);
  }

  @Post('messages/:id/delivery')
  ackDelivery(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Param('id') messageId: string
  ) {
    return this.messagingService.acknowledgeDelivery(userId, deviceId, messageId);
  }

  @Post('messages/read-batch')
  markReadBatch(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Body() dto: MarkReadBatchDto
  ) {
    return this.messagingService.markReadBatch(userId, deviceId, dto.conversationId, dto.messageIds);
  }

  @Post('messages/:id/read')
  markRead(
    @CurrentUser('userId') userId: string,
    @CurrentUser('deviceId') deviceId: string,
    @Param('id') messageId: string
  ) {
    return this.messagingService.markRead(userId, deviceId, messageId);
  }
}

