import 'message_model.dart';

class ScheduledMessageModel {
  final String id;
  final String conversationId;
  final String clientMessageId;
  final DateTime scheduledAt;
  final String status; // PENDING, PROCESSING, SENT, CANCELLED, FAILED
  final DateTime createdAt;
  final MessageModel previewMessage;
  final String? messageType;

  const ScheduledMessageModel({
    required this.id,
    required this.conversationId,
    required this.clientMessageId,
    required this.scheduledAt,
    required this.status,
    required this.createdAt,
    required this.previewMessage,
    this.messageType,
  });

  ScheduledMessageModel copyWith({
    DateTime? scheduledAt,
    String? status,
    MessageModel? previewMessage,
  }) {
    return ScheduledMessageModel(
      id: id,
      conversationId: conversationId,
      clientMessageId: clientMessageId,
      scheduledAt: scheduledAt ?? this.scheduledAt,
      status: status ?? this.status,
      createdAt: createdAt,
      previewMessage: previewMessage ?? this.previewMessage,
      messageType: messageType,
    );
  }
}
