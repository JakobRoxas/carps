import 'package:carps/controllers/app_controller.dart';
import 'package:carps/main.dart';
import 'package:carps/repositories/mock_carps_repository.dart';
import 'package:carps/views/events/event_form_view.dart';
import 'package:carps/views/home/search_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Routing, sign-out, search and shell fixes from the CARPS 2.0 bug review.
void main() {
  final now = DateTime(2026, 11, 24, 15);
  late AppController app;

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  Future<void> boot(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    app = AppController(MockCarpsRepository.seeded(now), clock: () => now);
    await tester.pumpWidget(CarpsApp(controller: app, showDemo: false));
    await settle(tester);
  }

  GoRouter router(WidgetTester tester) =>
      GoRouter.of(tester.element(find.byType(Scaffold).first));

  String location(WidgetTester tester) =>
      router(tester).routerDelegate.currentConfiguration.uri.toString();

  testWidgets('signed-out host page link goes to Login, then back after '
      'sign-in', (tester) async {
    await boot(tester);
    router(tester).go('/event/ev_bookclub/roster');
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(Uri.parse(location(tester)).path, '/login');
    expect(
      Uri.parse(location(tester)).queryParameters['from'],
      '/event/ev_bookclub/roster',
    );

    app.signIn(DemoIds.mika);
    await settle(tester);
    expect(location(tester), '/event/ev_bookclub/roster');
  });

  testWidgets('every host sub-page is closed to signed-out visitors', (
    tester,
  ) async {
    await boot(tester);
    for (final page in [
      'edit',
      'invites',
      'roster',
      'scan',
      'analytics',
      'reviews',
    ]) {
      router(tester).go('/event/ev_bookclub/$page');
      await settle(tester);
      expect(tester.takeException(), isNull, reason: page);
      expect(Uri.parse(location(tester)).path, '/login', reason: page);
    }
  });

  testWidgets('a return target cannot point outside the app', (tester) async {
    await boot(tester);
    router(tester).go('/login?from=//evil.example.com');
    await settle(tester);
    app.signIn(DemoIds.ana);
    await settle(tester);
    expect(location(tester), '/home');
  });

  testWidgets('public event listing still opens signed out in the local demo', (
    tester,
  ) async {
    await boot(tester);
    router(tester).go('/event/ev_bookclub');
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(location(tester), '/event/ev_bookclub');
  });

  testWidgets('signing out from a member page does not crash', (tester) async {
    await boot(tester);
    app.signIn(DemoIds.ana);
    await settle(tester);
    for (final page in ['/settings', '/profile', '/rsvps', '/feed']) {
      router(tester).go(page);
      await settle(tester);
      await app.signOut();
      await settle(tester);
      expect(tester.takeException(), isNull, reason: page);
      expect(find.text('Continue with Google'), findsOneWidget, reason: page);
      app.signIn(DemoIds.ana);
      await settle(tester);
    }
  });

  testWidgets('the raised part of the Create button is tappable', (
    tester,
  ) async {
    await boot(tester);
    app.signIn(DemoIds.mika);
    await settle(tester);
    final button = tester.getRect(find.byTooltip('Create event'));
    final barTop = tester
        .getRect(find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_BottomNav'))
        .top;
    // Tap 6 px below the top of the circle, which is above the bar itself.
    final raised = Offset(button.center.dx, button.top + 6);
    expect(raised.dy, lessThan(barTop));
    expect(find.byType(EventFormView), findsNothing);
    await tester.tapAt(raised);
    await settle(tester);
    expect(find.byType(EventFormView), findsOneWidget);
  });

  group('This weekend', () {
    (DateTime, DateTime) on(int day) => weekendRange(DateTime(2026, 11, day, 10));

    test('on a weekday it is the coming Saturday and Sunday', () {
      // 25 Nov 2026 is a Wednesday.
      expect(on(25), (DateTime(2026, 11, 28), DateTime(2026, 11, 30)));
    });

    test('on Saturday it starts today', () {
      expect(on(28), (DateTime(2026, 11, 28), DateTime(2026, 11, 30)));
    });

    test('on Sunday it is today, not next weekend', () {
      expect(on(29), (DateTime(2026, 11, 29), DateTime(2026, 11, 30)));
    });
  });
}
