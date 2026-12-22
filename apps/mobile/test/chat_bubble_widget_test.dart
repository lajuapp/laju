import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:laju_mobile/features/messaging/domain/models/group_plan_model.dart';
import 'package:laju_mobile/features/messaging/domain/models/message_model.dart';
import 'package:laju_mobile/features/messaging/domain/services/group_plan_service.dart';
import 'package:laju_mobile/features/messaging/presentation/widgets/chat_bubble.dart';
import 'package:laju_mobile/features/messaging/presentation/widgets/group_plan_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatBubble & GroupPlanCard rendering', () {
    testWidgets('renders text bubbles without LateInitializationError and supports swipe-to-reply',
        (WidgetTester tester) async {
      MessageModel? repliedTo;
      final incomingMsg = MessageModel(
        id: 'm1',
        conversationId: 'conv-1',
        senderName: 'Budi',
        content: 'Halo semua!',
        timestamp: DateTime(2026, 12, 22, 11, 20),
        isOutgoing: false,
      );
      final outgoingMsg = MessageModel(
        id: 'm2',
        conversationId: 'conv-1',
        senderName: 'Saya',
        content: 'Halo juga!',
        timestamp: DateTime(2026, 12, 22, 11, 21),
        isOutgoing: true,
        reactions: const ['👍'],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ChatBubble(
                  message: incomingMsg,
                  isGroup: true,
                  onReply: (m) => repliedTo = m,
                ),
                ChatBubble(
                  message: outgoingMsg,
                  isGroup: true,
                  onReply: (m) => repliedTo = m,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Halo semua!', findRichText: true), findsOneWidget);
      expect(find.textContaining('Halo juga!', findRichText: true), findsOneWidget);

      // Drag right (accounting for ~18px touch slop) to cross 55px reply threshold and settle
      await tester.drag(find.textContaining('Halo semua!', findRichText: true), const Offset(95, 0));
      await tester.pumpAndSettle();
      expect(repliedTo?.id, 'm1');
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders Poll, Checklist, Split Bill, and Event as standalone GroupPlanCard',
        (WidgetTester tester) async {
      final now = DateTime(2026, 12, 22, 12, 0);

      final poll = GroupPlanModel(
        id: 'plan-poll-1',
        conversationId: 'conv-group-1',
        creatorId: 'u1',
        creatorUsername: 'Budi',
        type: GroupPlanType.poll,
        title: 'Makan siang di mana?',
        status: GroupPlanStatus.active,
        createdAt: now,
        totalVoters: 3,
        items: const [
          GroupPlanItemModel(id: 'o1', label: 'Sate', position: 0, voteCount: 2, votedByMe: true),
          GroupPlanItemModel(id: 'o2', label: 'Bakso', position: 1, voteCount: 1, votedByMe: false),
        ],
      );
      final checklist = GroupPlanModel(
        id: 'plan-todo-1',
        conversationId: 'conv-group-1',
        creatorId: 'u1',
        creatorUsername: 'Budi',
        type: GroupPlanType.checklist,
        title: 'Persiapan Liburan',
        status: GroupPlanStatus.active,
        createdAt: now,
        items: const [
          GroupPlanItemModel(id: 't1', label: 'Booking hotel', position: 0, isDone: true, doneByUsername: 'Budi'),
          GroupPlanItemModel(id: 't2', label: 'Beli snack', position: 1, isDone: false, assigneeUsername: 'Siti'),
        ],
      );
      final split = GroupPlanModel(
        id: 'plan-split-1',
        conversationId: 'conv-group-1',
        creatorId: 'u1',
        creatorUsername: 'Budi',
        type: GroupPlanType.splitBill,
        title: 'Patungan Makan Malam',
        status: GroupPlanStatus.active,
        createdAt: now,
        paymentInfo: 'BCA 1234567890 a.n Budi',
        totalAmount: 200000,
        splitSummary: const SplitBillSummary(
          totalAmount: 200000,
          paidCount: 1,
          confirmedCount: 1,
          totalParticipants: 2,
          collectedAmount: 100000,
        ),
        splitParticipants: const [
          SplitParticipantModel(id: 'p1', userId: 'u1', username: 'Budi', amount: 100000, status: 'CONFIRMED'),
          SplitParticipantModel(id: 'p2', userId: 'u2', username: 'Siti', amount: 100000, status: 'UNPAID'),
        ],
      );
      final event = GroupPlanModel(
        id: 'plan-event-1',
        conversationId: 'conv-group-1',
        creatorId: 'u1',
        creatorUsername: 'Budi',
        type: GroupPlanType.event,
        title: 'Ngopi Sore',
        location: 'Senopati',
        status: GroupPlanStatus.active,
        dueAt: now.add(const Duration(days: 1)),
        createdAt: now,
        rsvpSummary: const EventRsvpSummary(
          going: [PlanUserRef(userId: 'u1', username: 'Budi')],
          myStatus: 'GOING',
        ),
      );

      for (final p in [poll, checklist, split, event]) {
        GroupPlanService.instance.planNotifier(p.id).value = p;
      }

      MessageModel planMsg(GroupPlanModel p, bool isOut) => MessageModel(
            id: 'msg-${p.id}',
            conversationId: p.conversationId,
            senderName: p.creatorUsername,
            content: jsonEncode({
              'type': 'group_plan',
              'planId': p.id,
              'planType': p.type.apiValue,
              'title': p.title,
            }),
            timestamp: now,
            isOutgoing: isOut,
            reactions: const ['🔥'],
          );

      // Test at narrow mobile viewport (360x800) to guarantee zero horizontal overflows
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ChatBubble(message: planMsg(poll, false), isGroup: true, onReply: (_) {}),
                ChatBubble(message: planMsg(checklist, true), isGroup: true, onReply: (_) {}),
                ChatBubble(message: planMsg(split, false), isGroup: true, onReply: (_) {}),
                ChatBubble(message: planMsg(event, true), isGroup: true, onReply: (_) {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(GroupPlanCard), findsWidgets);
      expect(find.text('Makan siang di mana?'), findsOneWidget);
      expect(find.text('Persiapan Liburan'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Patungan Makan Malam'), 200);
      await tester.pumpAndSettle();
      expect(find.text('Patungan Makan Malam'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Ngopi Sore'), 200);
      await tester.pumpAndSettle();
      expect(find.text('Ngopi Sore'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
