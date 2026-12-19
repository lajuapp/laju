class ApiEndpoints {
  ApiEndpoints._();

  // Health
  static const String health = '/health';

  // Auth
  static const String sendOtp = '/auth/send-otp';
  static const String verifyOtp = '/auth/verify-otp';
  static const String register = '/auth/register';
  static const String login = '/auth/login';
  static const String verify2Fa = '/auth/verify-2fa';
  static const String logout = '/auth/logout';
  static const String refreshDevice = '/auth/refresh-device';
  static const String authPasskeys = '/auth/passkeys';
  static const String authPasskeysRegister = '/auth/passkeys/register';
  static String authPasskeyById(String id) => '/auth/passkeys/$id';
  static const String authPasskeyChallenge = '/auth/passkeys/challenge';
  static const String authPasskeyVerify = '/auth/passkeys/verify';

  // Users
  static const String currentUser = '/users/me';
  static const String userPrivacy = '/users/me/privacy';
  static const String userExport = '/users/me/export';
  static const String userQrReset = '/users/me/qr-reset';
  static const String userBlocked = '/users/blocked';
  static String userBlockedById(String id) => '/users/blocked/$id';
  static const String userContacts = '/users/contacts';
  static String userContactById(String id) => '/users/contacts/$id';
  static const String users = '/users';
  static String userById(String id) => '/users/$id';
  static const String userReport = '/users/report';
  static const String userSupport = '/users/support';
  static String userTrustScore(String id) => '/users/$id/trust-score';

  // Conversations
  static const String conversations = '/conversations';
  static String conversationById(String id) => '/conversations/$id';
  static String conversationMembers(String id) => '/conversations/$id/members';
  static String conversationMemberRole(String id, String userId) => '/conversations/$id/members/$userId';
  static String conversationLeave(String id) => '/conversations/$id/leave';
  static String conversationTransferOwnership(String id) => '/conversations/$id/transfer-ownership';
  static String conversationMessages(String id) => '/conversations/$id/messages';
  static String conversationScheduledMessages(String id) => '/conversations/$id/scheduled-messages';
  static String scheduledMessageById(String id) => '/scheduled-messages/$id';
  static String scheduledMessageSendNow(String id) => '/scheduled-messages/$id/send-now';
  static String conversationTyping(String id) => '/conversations/$id/typing';
  static String conversationDestructiveWipe(String id) => '/conversations/$id/destructive-wipe';
  static String conversationDeleteGroup(String id) => '/conversations/$id/delete-group';
  static String conversationClearForMe(String id) => '/conversations/$id/clear-for-me';
  static String conversationClearAll(String id) => '/conversations/$id/clear-all';
  static String conversationPreferences(String id) => '/conversations/$id/preferences';
  static String conversationInviteLink(String id) => '/conversations/$id/invite-link';
  static String conversationJoinByCode(String code) => '/conversations/join/$code';
  static String conversationJoinRequests(String id) => '/conversations/$id/join-requests';
  static String conversationReviewJoinRequest(String id, String requestId) =>
      '/conversations/$id/join-requests/$requestId';
  static String conversationLiveLocation(String id) => '/conversations/$id/live-location';
  static String conversationLiveLocationStop(String id, String messageId) =>
      '/conversations/$id/live-location/$messageId';

  // Group Planning & Pinned Messages
  static String conversationPins(String id) => '/conversations/$id/pins';
  static String conversationPinById(String id, String messageId) => '/conversations/$id/pins/$messageId';
  static String conversationPlans(String id) => '/conversations/$id/plans';
  static String conversationPlanById(String id, String planId) => '/conversations/$id/plans/$planId';
  static String conversationPlanVote(String id, String planId) => '/conversations/$id/plans/$planId/vote';
  static String conversationPlanItems(String id, String planId) => '/conversations/$id/plans/$planId/items';
  static String conversationPlanItemById(String id, String planId, String itemId) =>
      '/conversations/$id/plans/$planId/items/$itemId';
  static String conversationPlanRsvp(String id, String planId) => '/conversations/$id/plans/$planId/rsvp';
  static String conversationPlanSplitStatus(String id, String planId) =>
      '/conversations/$id/plans/$planId/split-status';
  static String conversationPlanClose(String id, String planId) => '/conversations/$id/plans/$planId/close';
  static String conversationPlanConvertToEvent(String id, String planId) =>
      '/conversations/$id/plans/$planId/convert-to-event';

  // Messages
  static String messageById(String id) => '/messages/$id';
  static String messageDeleteForMe(String id) => '/messages/$id/delete-for-me';
  static String messageRead(String id) => '/messages/$id/read';
  static const String messagesReadBatch = '/messages/read-batch';
  static String messageDelivery(String id) => '/messages/$id/delivery';

  // Calls
  static const String calls = '/calls';
  static const String callGroup = '/calls/group';
  static String callInvite(String id) => '/calls/$id/invite';
  static const String callIceServers = '/calls/ice-servers';
  static const String callIncoming = '/calls/incoming';
  static const String callHistory = '/calls/history';
  static String callById(String id) => '/calls/$id';
  static String callAccept(String id) => '/calls/$id/accept';
  static String callReject(String id) => '/calls/$id/reject';
  static String callEnd(String id) => '/calls/$id/end';
  static String callSignal(String id) => '/calls/$id/signal';
  static String callSignals(String id) => '/calls/$id/signals';
  static String callAudioChunk(String id) => '/calls/$id/audio-chunk';
  static String callAudioChunks(String id) => '/calls/$id/audio-chunks';
  static String callVideoFrame(String id) => '/calls/$id/video-frame';
  static String callMediaStream(String id) => '/calls/$id/media-stream';

  // Attachments
  static const String attachmentAvatar = '/attachments/avatar';
  static const String attachmentMedia = '/attachments/media';
  static String attachmentMediaBlob(String blobId) => '/attachments/media/$blobId';
  static String attachmentUpload(String messageId) => '/attachments/$messageId';
  static String attachmentDownload(String blobId) => '/attachments/$blobId';

  // Devices & Identity
  static const String devices = '/devices';
  static const String deviceLinkApprove = '/devices/link/approve';
  static const String deviceChallenge = '/devices/challenge';
  static const String deviceVerify = '/devices/verify';
  static const String devicePushToken = '/devices/push-token';
  static const String deviceTestPush = '/devices/test-push';
  static const String devicePushStream = '/devices/push-stream';
  static const String deviceGotifyConfig = '/devices/gotify-config';
  static String deviceRevoke(String id) => '/devices/$id/revoke';
  static const String identityRegister = '/identity/register';
  static const String identityRestore = '/identity/restore';
  static String identityTransferStatus(String id) => '/identity/transfer-status/$id';
  static const String identityTransferResponse = '/identity/transfer-response';
  static const String identityPendingTransfer = '/identity/pending-transfer';
  static const String identityMe = '/identity/me';

  // Migration
  static const String migrationStart = '/migration/start';
  static String migrationJoin(String id) => '/migration/$id/join';
  static String migrationVerify(String id) => '/migration/$id/verify';
  static String migrationCommit(String id) => '/migration/$id/commit';
  static String migrationCancel(String id) => '/migration/$id/cancel';
  static String migrationStatus(String id) => '/migration/$id/status';

  // Status (Stories)
  static const String status = '/status';
  static const String statusUpload = '/status/upload';
  static String statusMedia(String blobId) => '/status/media/$blobId';
  static const String statusMe = '/status/me';
  static const String statusContacts = '/status/contacts';
  static const String statusMuted = '/status/muted';
  static String statusMuteContact(String targetUserId) => '/status/muted/$targetUserId';
  static const String statusOfficial = '/status/official';
  static String statusOfficialView(String id) => '/status/official/$id/view';
  static String statusView(String id) => '/status/$id/view';
  static String statusViews(String id) => '/status/$id/views';
  static String statusReact(String id) => '/status/$id/react';
  static String statusById(String id) => '/status/$id';

  // Message Reactions
  static String messageReactions(String messageId) => '/messages/$messageId/reactions';
  static String messageReactionDelete(String messageId, String emoji) =>
      '/messages/$messageId/reactions/$emoji';

  // Dynamic Content (Wallpapers & Stickers from Backoffice)
  static const String publicWallpapers = '/admin/wallpapers/public';
  static const String publicStickers = '/admin/stickers/public';

  // App System Config & Update
  static const String publicAppConfig = '/admin/app-config/public';

  // LAJU Verify (External OTP Gateway & Connected Apps)
  static const String gatewayVerifyInbox = '/gateway/verify-inbox';
  static String gatewayOtpAck(String requestId) => '/gateway/otp/$requestId/ack';
  static String gatewayConnectPreview(String token) => '/gateway/connect/preview/$token';
  static const String gatewayConnectConfirm = '/gateway/connect/confirm';
  static String gatewayChallengeRespond(String requestId) => '/gateway/challenge/$requestId/respond';
  static const String gatewayConnectedApps = '/gateway/connected-apps';
  static String gatewayBlockApp(String appId) => '/gateway/connected-apps/$appId/block';
  static String gatewayUnblockApp(String appId) => '/gateway/connected-apps/$appId/unblock';
  static String gatewayRevokeApp(String appId) => '/gateway/connected-apps/$appId';
}


