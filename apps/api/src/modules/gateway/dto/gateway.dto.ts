import {
  IsString,
  IsNotEmpty,
  IsOptional,
  IsIn,
  IsInt,
  Min,
  Max,
  Matches,
  IsBoolean,
  IsArray,
  IsObject,
  IsUrl,
} from 'class-validator';

export class SendExternalOtpDto {
  @IsString()
  @IsNotEmpty()
  recipient: string;

  @IsString()
  @IsOptional()
  @IsIn(['USERNAME', 'LINK_TOKEN'])
  recipientType?: 'USERNAME' | 'LINK_TOKEN';

  @IsString()
  @IsOptional()
  @IsIn(['LOGIN', 'REGISTER', 'TRANSACTION', 'RESET_ACCESS'])
  purpose?: 'LOGIN' | 'REGISTER' | 'TRANSACTION' | 'RESET_ACCESS';

  @IsString()
  @IsOptional()
  @IsIn(['LAJU_GENERATED', 'PARTNER_PROVIDED'])
  codeMode?: 'LAJU_GENERATED' | 'PARTNER_PROVIDED';

  @IsString()
  @IsOptional()
  @Matches(/^\d{4,8}$/, { message: 'Kode OTP harus terdiri dari 4 hingga 8 digit angka' })
  code?: string;

  @IsInt()
  @IsOptional()
  @Min(4)
  @Max(8)
  codeLength?: number;

  @IsInt()
  @IsOptional()
  @Min(60)
  @Max(600)
  ttlSeconds?: number;

  @IsObject()
  @IsOptional()
  metadata?: Record<string, any>;
}

export class VerifyExternalOtpDto {
  @IsString()
  @IsNotEmpty()
  requestId: string;

  @IsString()
  @IsNotEmpty()
  @Matches(/^\d{4,8}$/, { message: 'Kode OTP harus terdiri dari 4 hingga 8 digit angka' })
  code: string;
}

export class CreateConnectSessionDto {
  @IsInt()
  @IsOptional()
  @Min(60)
  @Max(600)
  ttlSeconds?: number;

  @IsString()
  @IsOptional()
  state?: string;
}

export class SendAuthChallengeDto {
  @IsString()
  @IsNotEmpty()
  recipient: string;

  @IsString()
  @IsOptional()
  @IsIn(['USERNAME', 'LINK_TOKEN'])
  recipientType?: 'USERNAME' | 'LINK_TOKEN';

  @IsString()
  @IsOptional()
  @IsIn(['LOGIN', 'REGISTER', 'TRANSACTION', 'RESET_ACCESS'])
  purpose?: 'LOGIN' | 'REGISTER' | 'TRANSACTION' | 'RESET_ACCESS';

  @IsString()
  @IsOptional()
  ip?: string;

  @IsString()
  @IsOptional()
  location?: string;

  @IsString()
  @IsOptional()
  device?: string;

  @IsInt()
  @IsOptional()
  @Min(60)
  @Max(300)
  ttlSeconds?: number;
}

export class ConfirmConnectSessionDto {
  @IsString()
  @IsNotEmpty()
  sessionToken: string;
}

export class RespondAuthChallengeDto {
  @IsString()
  @IsIn(['APPROVE', 'REJECT'])
  action: 'APPROVE' | 'REJECT';

  @IsString()
  @IsOptional()
  selectedNumber?: string;
}

export class CreateExternalAppDto {
  @IsString()
  @IsNotEmpty()
  name: string;

  @IsString()
  @IsOptional()
  slug?: string;

  @IsString()
  @IsOptional()
  domain?: string;

  @IsString()
  @IsOptional()
  logoUrl?: string;

  @IsString()
  @IsOptional()
  @IsUrl({ require_tld: false }, { message: 'webhookUrl harus berupa URL valid' })
  webhookUrl?: string;

  @IsArray()
  @IsString({ each: true })
  @IsOptional()
  allowedIps?: string[];

  @IsBoolean()
  @IsOptional()
  allowUsernameTarget?: boolean;

  @IsInt()
  @IsOptional()
  @Min(5)
  @Max(5000)
  rateLimitPerMin?: number;

  @IsInt()
  @IsOptional()
  @Min(1)
  @Max(20)
  maxOtpPerUser5Min?: number;
}

export class UpdateExternalAppDto {
  @IsString()
  @IsOptional()
  name?: string;

  @IsString()
  @IsOptional()
  domain?: string;

  @IsString()
  @IsOptional()
  logoUrl?: string;

  @IsString()
  @IsOptional()
  webhookUrl?: string;

  @IsArray()
  @IsString({ each: true })
  @IsOptional()
  allowedIps?: string[];

  @IsBoolean()
  @IsOptional()
  allowUsernameTarget?: boolean;

  @IsInt()
  @IsOptional()
  @Min(5)
  @Max(5000)
  rateLimitPerMin?: number;

  @IsInt()
  @IsOptional()
  @Min(1)
  @Max(20)
  maxOtpPerUser5Min?: number;

  @IsString()
  @IsOptional()
  @IsIn(['ACTIVE', 'SUSPENDED', 'REVOKED'])
  status?: 'ACTIVE' | 'SUSPENDED' | 'REVOKED';
}
