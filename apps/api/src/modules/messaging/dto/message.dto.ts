import { IsNotEmpty, IsString, IsEnum, IsOptional, IsNumber, IsArray, ArrayMaxSize, IsDateString } from 'class-validator';
import { MessageType } from '@secure-messenger/shared-types';

export class SendMessageDto {
  @IsString()
  @IsNotEmpty()
  clientMessageId: string;

  @IsString()
  @IsNotEmpty()
  ciphertext: string;

  @IsString()
  @IsNotEmpty()
  nonce: string;

  @IsEnum(MessageType)
  @IsOptional()
  messageType?: MessageType;

  @IsNumber()
  @IsOptional()
  expiresInSeconds?: number;
}

export class ScheduleMessageDto extends SendMessageDto {
  @IsDateString()
  @IsNotEmpty()
  scheduledAt: string;
}

export class UpdateScheduledMessageDto {
  @IsDateString()
  @IsOptional()
  scheduledAt?: string;

  @IsString()
  @IsOptional()
  ciphertext?: string;

  @IsString()
  @IsOptional()
  nonce?: string;
}

export class EditMessageDto {
  @IsString()
  @IsNotEmpty()
  ciphertext: string;
}

export class AddReactionDto {
  @IsString()
  @IsNotEmpty()
  emoji: string;
}

export class MarkReadBatchDto {
  @IsString()
  @IsNotEmpty()
  conversationId: string;

  @IsArray()
  @ArrayMaxSize(100)
  @IsString({ each: true })
  messageIds: string[];
}

