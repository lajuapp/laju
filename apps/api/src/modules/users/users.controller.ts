import {
  Controller,
  Get,
  Post,
  Patch,
  Delete,
  Param,
  Body,
  Query,
  Ip,
  Req,
  UseGuards
} from '@nestjs/common';
import { UsersService } from './users.service';
import { UpdateUserProfileDto, SearchUsersQueryDto } from './dto/users.dto';
import { CreateUserReportDto, ReviewUserReportDto } from './dto/reports.dto';
import { JwtAuthGuard } from '../../common/guards/jwt-auth.guard';
import { AdminAuthGuard } from '../../common/guards/admin-auth.guard';
import { RequirePermissions } from '../../common/decorators/permissions.decorator';
import { CurrentUser } from '../../common/decorators/current-user.decorator';
import { AdminPermission } from '@secure-messenger/shared-types';

@Controller('users')
export class UsersController {
  constructor(private readonly usersService: UsersService) {}

  @Get('me')
  @UseGuards(JwtAuthGuard)
  getProfile(@CurrentUser('userId') userId: string) {
    return this.usersService.getProfile(userId);
  }

  @Patch('me')
  @UseGuards(JwtAuthGuard)
  updateProfile(
    @CurrentUser('userId') userId: string,
    @Body() dto: UpdateUserProfileDto
  ) {
    return this.usersService.updateProfile(userId, dto);
  }

  @Delete('me')
  @UseGuards(JwtAuthGuard)
  deleteAccount(
    @CurrentUser('userId') userId: string,
    @Body('reason') reason?: string,
    @Ip() ip?: string
  ) {
    return this.usersService.deleteAccount(userId, reason, ip);
  }

  @Post('report')
  @UseGuards(JwtAuthGuard)
  createReport(
    @CurrentUser('userId') userId: string,
    @Body() dto: CreateUserReportDto
  ) {
    return this.usersService.createUserReport(userId, dto);
  }

  @Get('reports/all')
  @UseGuards(AdminAuthGuard)
  @RequirePermissions(AdminPermission.USER_SUSPEND)
  listReports(
    @Query('status') status?: string,
    @Query('limit') limit?: string,
    @Query('offset') offset?: string
  ) {
    return this.usersService.listReports(status, limit, offset);
  }

  @Patch('reports/:id/review')
  @UseGuards(AdminAuthGuard)
  @RequirePermissions(AdminPermission.USER_SUSPEND)
  reviewReport(
    @Req() req: any,
    @Param('id') reportId: string,
    @Body() dto: ReviewUserReportDto
  ) {
    const reviewerId = req?.admin?.adminId || 'ADMIN';
    return this.usersService.reviewReport(reportId, reviewerId, dto);
  }

  @Get(':id/trust-score')
  @UseGuards(JwtAuthGuard)
  getTrustScore(@Param('id') id: string) {
    return this.usersService.getUserTrustScore(id);
  }

  @Get()
  @UseGuards(JwtAuthGuard)
  searchUsers(
    @CurrentUser('userId') userId: string,
    @Query() query: SearchUsersQueryDto
  ) {
    return this.usersService.searchUsers(userId, query.q, query.limit, query.offset);
  }

  @Get('support/my-tickets')
  @UseGuards(JwtAuthGuard)
  getMyTickets(@CurrentUser('userId') userId: string) {
    return this.usersService.getUserTickets(userId);
  }

  @Post('support')
  @UseGuards(JwtAuthGuard)
  createSupportTicket(
    @CurrentUser('userId') userId: string,
    @Body() body: { subject: string; message: string; category?: string; appVersion?: string }
  ) {
    return this.usersService.createSupportTicket(userId, body);
  }

  @Get(':id')
  @UseGuards(JwtAuthGuard)
  getUserById(@Param('id') id: string) {
    return this.usersService.getUserById(id);
  }
}

