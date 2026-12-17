import { IsOptional, IsString, IsEmail, Matches, MinLength, MaxLength, IsBoolean, ValidateIf, IsArray, IsInt, Min } from 'class-validator';

export class UpdateUserProfileDto {
  @IsOptional()
  @IsString()
  @MinLength(3)
  @MaxLength(30)
  @Matches(/^[a-zA-Z0-9_]+$/, { message: 'Username can only contain letters, numbers, and underscores' })
  username?: string;

  @IsOptional()
  @ValidateIf((_, v) => v != null && v !== '')
  @IsEmail({}, { message: 'Must be a valid email address' })
  email?: string;

  @IsOptional()
  @ValidateIf((_, v) => v != null && v !== '')
  @IsString()
  @Matches(/^\+?[1-9]\d{1,14}$/, { message: 'Must be a valid E.164 phone number' })
  phoneNumber?: string;

  @IsOptional()
  @IsString()
  @MaxLength(140)
  status?: string;

  @IsOptional()
  @IsBoolean()
  twoFactorEnabled?: boolean;

  @IsOptional()
  @ValidateIf((_, v) => v != null && v !== '')
  @IsString()
  @MinLength(4)
  @MaxLength(6)
  twoFactorPin?: string;

  @IsOptional()
  @IsString()
  avatarUrl?: string;

  @IsOptional()
  @IsString()
  @MaxLength(128)
  e2eePublicKey?: string;

  @IsOptional()
  @IsBoolean()
  securityNotificationsEnabled?: boolean;
}

export class UpdatePrivacyDto {
  @IsOptional()
  @IsString()
  privacyLastSeen?: string;

  @IsOptional()
  @IsString()
  privacyProfilePhoto?: string;

  @IsOptional()
  @IsString()
  privacyAbout?: string;

  @IsOptional()
  @IsString()
  privacyGroups?: string;

  @IsOptional()
  @IsBoolean()
  privacyReadReceipts?: boolean;

  @IsOptional()
  @IsInt()
  @Min(0)
  privacyDisappearingSeconds?: number | null;

  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  privacyLastSeenExcludedIds?: string[];

  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  privacyProfilePhotoExcludedIds?: string[];

  @IsOptional()
  @IsBoolean()
  securityNotificationsEnabled?: boolean;
}

export class BlockUserDto {
  @IsString()
  targetUserId!: string;
}

export class SyncContactDto {
  @IsString()
  contactUserId!: string;

  @IsOptional()
  @IsString()
  @MaxLength(80)
  displayName?: string;

  @IsOptional()
  @IsString()
  @MaxLength(32)
  phoneNumber?: string;
}

export class SearchUsersQueryDto {
  @IsOptional()
  @IsString()
  q?: string;

  @IsOptional()
  limit?: string;

  @IsOptional()
  offset?: string;
}
