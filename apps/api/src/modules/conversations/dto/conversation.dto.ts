import { IsNotEmpty, IsString, IsArray, IsEnum, IsOptional, IsBoolean, IsInt, Min, IsNumber } from 'class-validator';
import { ConversationType, ConversationRole } from '@secure-messenger/shared-types';

export class CreateConversationDto {
  @IsEnum(ConversationType)
  type: ConversationType;

  @IsString()
  @IsOptional()
  title?: string;

  @IsString()
  @IsOptional()
  description?: string;

  @IsArray()
  @IsString({ each: true })
  @IsNotEmpty({ each: true })
  participantUserIds: string[];

  @IsString()
  @IsOptional()
  wallpaperId?: string;

  @IsString()
  @IsOptional()
  killPin?: string;

  @IsString()
  @IsOptional()
  avatarUrl?: string;

  @IsArray()
  @IsString({ each: true })
  @IsOptional()
  authorizedWipeUserIds?: string[];

  @IsOptional()
  @IsInt()
  @Min(0)
  disappearingSeconds?: number | null;

  @IsOptional()
  permissions?: {
    canEditGroupInfo?: boolean;
    canSendMessages?: boolean;
    canAddMembers?: boolean;
    requireApprovalToJoin?: boolean;
  };
}

export class AddMemberDto {
  @IsString()
  @IsNotEmpty()
  userId: string;

  @IsEnum(ConversationRole)
  @IsOptional()
  role?: ConversationRole;
}

export class ChangeMemberRoleDto {
  @IsEnum(ConversationRole)
  role: ConversationRole;
}

export class UpdateConversationDto {
  @IsString()
  @IsOptional()
  title?: string;

  @IsString()
  @IsOptional()
  description?: string;

  @IsString()
  @IsOptional()
  wallpaperId?: string;

  @IsString()
  @IsOptional()
  killPin?: string;

  @IsString()
  @IsOptional()
  avatarUrl?: string;

  @IsArray()
  @IsString({ each: true })
  @IsOptional()
  authorizedWipeUserIds?: string[];

  @IsOptional()
  @IsInt()
  @Min(0)
  disappearingSeconds?: number | null;

  @IsOptional()
  permissions?: {
    canEditGroupInfo?: boolean;
    canSendMessages?: boolean;
    canAddMembers?: boolean;
    requireApprovalToJoin?: boolean;
  };
}

export class UpdateConversationPreferencesDto {
  @IsOptional()
  @IsBoolean()
  isPinned?: boolean;

  @IsOptional()
  @IsBoolean()
  isArchived?: boolean;

  @IsOptional()
  @IsBoolean()
  isLocked?: boolean;

  @IsOptional()
  @IsBoolean()
  isMuted?: boolean;

  @IsOptional()
  @IsBoolean()
  isFavorite?: boolean;

  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  labels?: string[];
}

export class LiveLocationUpdateDto {
  @IsString()
  @IsNotEmpty()
  messageId!: string;

  @IsNumber()
  latitude!: number;

  @IsNumber()
  longitude!: number;

  @IsOptional()
  @IsNumber()
  accuracy?: number;

  @IsOptional()
  @IsString()
  expiresAt?: string;
}

export class DestructiveWipeDto {
  @IsString()
  @IsNotEmpty()
  pin: string;
}

export class DeleteGroupDto {
  @IsString()
  @IsNotEmpty()
  pin: string;
}


