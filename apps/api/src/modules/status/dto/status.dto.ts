import { IsArray, IsEnum, IsIn, IsNotEmpty, IsOptional, IsString } from 'class-validator';

export enum StatusTypeDto {
  TEXT = 'TEXT',
  IMAGE = 'IMAGE',
  VIDEO = 'VIDEO'
}

export class CreateStatusDto {
  @IsEnum(StatusTypeDto)
  @IsOptional()
  type?: StatusTypeDto;

  @IsString()
  @IsNotEmpty()
  content: string;

  @IsString()
  @IsOptional()
  caption?: string;

  @IsString()
  @IsOptional()
  backgroundColor?: string;

  @IsString()
  @IsOptional()
  fontStyle?: string;

  @IsOptional()
  @IsIn(['contacts', 'contacts_except', 'only_share'])
  privacyMode?: 'contacts' | 'contacts_except' | 'only_share';

  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  allowedUserIds?: string[];

  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  excludedUserIds?: string[];
}

export class ReactStatusDto {
  @IsString()
  @IsNotEmpty()
  emoji: string;
}

