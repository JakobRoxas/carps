import 'package:carps/controllers/app_controller.dart';
import 'package:carps/core/theme/carps_colors.dart';
import 'package:carps/core/widgets/carps_widgets.dart';
import 'package:carps/main.dart';
import 'package:carps/repositories/mock_carps_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// On a wide web window the black sheet must span the content area and
/// reach the bottom of the window, however short the content is.
void main() {
  final now = DateTime(2026, 11, 24, 15);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  for (final (page, user) in [
    ('/history', DemoIds.ana),
    ('/profile', DemoIds.ana),
    ('/rsvps', DemoIds.ana),
    ('/event/${DemoIds.pickleballPast}/reviews', DemoIds.mika),
    ('/event/${DemoIds.pickleballPast}/analytics', DemoIds.mika),
    ('/event/${DemoIds.pickleballPast}/roster', DemoIds.mika),
  ]) {
    testWidgets('$page: sheet is full width and reaches the bottom on desktop',
        (tester) async {
      const window = Size(1440, 900);
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = AppController(
        MockCarpsRepository.seeded(now),
        clock: () => now,
      );
      await tester.pumpWidget(CarpsApp(controller: app, showDemo: false));
      await settle(tester);
      app.signIn(user);
      await settle(tester);
      GoRouter.of(tester.element(find.byType(Scaffold).first)).go(page);
      await settle(tester);
      expect(tester.takeException(), isNull);

      final sheet = tester.getRect(find.byType(DarkSheet).first);
      // Desktop shows a navigation rail on the left; the sheet spans the
      // whole content area to its right, not a 720 px column.
      expect(sheet.right, window.width, reason: 'sheet reaches the right edge');
      expect(sheet.width, greaterThan(1000), reason: 'not a narrow card');

      // Something black covers the bottom row of the window under the sheet.
      final black = find.byWidgetPredicate((w) =>
          (w is ColoredBox && w.color == CarpsColors.light.inverse) ||
          w is DarkSheet);
      final bottoms = tester
          .widgetList(black)
          .map((w) => tester.getRect(find.byWidget(w)))
          .where((r) => r.left <= sheet.left + 1 && r.right >= sheet.right - 1)
          .map((r) => r.bottom);
      expect(bottoms.any((b) => b >= window.height - 0.5), isTrue,
          reason: 'black reaches the bottom of the window');
    });
  }
}
