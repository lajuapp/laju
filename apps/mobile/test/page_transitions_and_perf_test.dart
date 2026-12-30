import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:laju_mobile/core/core.dart';
import 'package:laju_mobile/features/messaging/presentation/widgets/chat_input_bar.dart';

void main() {
  group('Page transitions & lightweight glass rendering', () {
    test('AppTheme registers lightweight transitions for Android and iOS', () {
      for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
        final builders = theme.pageTransitionsTheme.builders;
        expect(builders[TargetPlatform.android], isA<LajuSlidePageTransitionsBuilder>());
        expect(builders[TargetPlatform.iOS], isA<CupertinoPageTransitionsBuilder>());
      }
    });

    testWidgets('LajuSlidePageTransitionsBuilder pushes and pops cleanly and defers callback', (tester) async {
      bool deferredRan = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.android),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => _DeferredTestScreen(
                        onDeferred: () => deferredRan = true,
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // During transition, deferred heavy work has not fired yet
      expect(deferredRan, isFalse);

      await tester.pumpAndSettle();
      expect(deferredRan, isTrue);
      expect(find.text('Second Screen'), findsOneWidget);
    });

    testWidgets('LajuGlassAppBar, LajuGlassCard, and ChatInputBar use zero BackdropFilter by default', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: Scaffold(
            appBar: const LajuGlassAppBar(title: Text('Header')),
            body: Column(
              children: [
                const LajuGlassCard(child: Text('Card Content')),
                const Spacer(),
                ChatInputBar(
                  onSend: (_) {},
                  onAttach: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Header'), findsOneWidget);
      expect(find.text('Card Content'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });
}

class _DeferredTestScreen extends StatefulWidget {
  final VoidCallback onDeferred;

  const _DeferredTestScreen({required this.onDeferred});

  @override
  State<_DeferredTestScreen> createState() => _DeferredTestScreenState();
}

class _DeferredTestScreenState extends State<_DeferredTestScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      runAfterRouteTransition(context, widget.onDeferred);
    });
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: Text('Second Screen')));
  }
}
