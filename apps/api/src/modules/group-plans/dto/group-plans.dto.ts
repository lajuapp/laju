import {
  IsString,
  IsOptional,
  IsBoolean,
  IsArray,
  IsEnum,
  IsInt,
  IsNumber,
  IsIn,
  Min,
  MaxLength,
  ValidateNested,
  ArrayMinSize,
  ArrayMaxSize,
} from 'class-validator';
import { Type } from 'class-transformer';

export enum GroupPlanTypeDto {
  POLL = 'POLL',
  CHECKLIST = 'CHECKLIST',
  EVENT = 'EVENT',
  SPLIT_BILL = 'SPLIT_BILL',
}

export class PinMessageDto {
  @IsString()
  messageId: string;
}

export class CreatePlanItemDto {
  @IsString()
  @MaxLength(240)
  label: string;

  @IsOptional()
  @IsString()
  assigneeUserId?: string;

  @IsOptional()
  @IsInt()
  @Min(0)
  amount?: number;
}

export class SplitParticipantDto {
  @IsString()
  userId: string;

  @IsInt()
  @Min(0)
  amount: number;
}

export class CreateGroupPlanDto {
  @IsEnum(GroupPlanTypeDto)
  type: GroupPlanTypeDto;

  @IsString()
  @MaxLength(180)
  title: string;

  @IsOptional()
  @IsString()
  @MaxLength(1000)
  description?: string;

  // Poll options or Checklist items
  @IsOptional()
  @IsArray()
  @ArrayMaxSize(30)
  @ValidateNested({ each: true })
  @Type(() => CreatePlanItemDto)
  items?: CreatePlanItemDto[];

  // Poll config
  @IsOptional()
  @IsBoolean()
  allowMultiple?: boolean;

  @IsOptional()
  @IsBoolean()
  isAnonymous?: boolean;

  // Event / Poll deadline ISO string
  @IsOptional()
  @IsString()
  dueAt?: string;

  // Event location
  @IsOptional()
  @IsString()
  @MaxLength(240)
  location?: string;

  @IsOptional()
  @IsNumber()
  latitude?: number;

  @IsOptional()
  @IsNumber()
  longitude?: number;

  // Split bill config
  @IsOptional()
  @IsInt()
  @Min(0)
  totalAmount?: number;

  @IsOptional()
  @IsString()
  @MaxLength(300)
  paymentInfo?: string;

  @IsOptional()
  @IsArray()
  @ArrayMaxSize(100)
  @ValidateNested({ each: true })
  @Type(() => SplitParticipantDto)
  participants?: SplitParticipantDto[];

  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  participantUserIds?: string[];
}

export class VotePollDto {
  @IsArray()
  @ArrayMaxSize(20)
  @IsString({ each: true })
  optionIds: string[];
}

export class AddChecklistItemDto {
  @IsString()
  @MaxLength(240)
  label: string;

  @IsOptional()
  @IsString()
  assigneeUserId?: string;
}

export class UpdateChecklistItemDto {
  @IsOptional()
  @IsBoolean()
  isDone?: boolean;

  @IsOptional()
  @IsString()
  @MaxLength(240)
  label?: string;

  @IsOptional()
  @IsString()
  assigneeUserId?: string | null;
}

export class EventRsvpDto {
  @IsString()
  @IsIn(['GOING', 'MAYBE', 'NOT_GOING'])
  status: 'GOING' | 'MAYBE' | 'NOT_GOING';
}

export class UpdateSplitStatusDto {
  @IsOptional()
  @IsString()
  targetUserId?: string;

  @IsString()
  @IsIn(['UNPAID', 'PAID', 'CONFIRMED'])
  status: 'UNPAID' | 'PAID' | 'CONFIRMED';

  @IsOptional()
  @IsString()
  @MaxLength(300)
  note?: string;

  @IsOptional()
  @IsString()
  @MaxLength(500)
  proofUrl?: string;
}

export class CloseGroupPlanDto {
  @IsOptional()
  @IsString()
  @IsIn(['ACTIVE', 'CLOSED', 'COMPLETED', 'CANCELLED'])
  status?: 'ACTIVE' | 'CLOSED' | 'COMPLETED' | 'CANCELLED';
}

export class ConvertPollToEventDto {
  @IsOptional()
  @IsString()
  @MaxLength(180)
  title?: string;

  @IsOptional()
  @IsString()
  dueAt?: string;

  @IsOptional()
  @IsString()
  @MaxLength(240)
  location?: string;

  @IsOptional()
  @IsArray()
  @ArrayMinSize(1)
  @IsString({ each: true })
  optionIds?: string[];
}
