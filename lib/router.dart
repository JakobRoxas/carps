import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'controllers/app_controller.dart';
import 'views/admin/admin_view.dart';
import 'views/auth/login_view.dart';
import 'views/auth/recovery_view.dart';
import 'views/events/analytics_view.dart';
import 'views/events/event_detail_view.dart';
import 'views/events/event_form_view.dart';
import 'views/events/invites_view.dart';
import 'views/events/pass_view.dart';
import 'views/events/reviews_view.dart';
import 'views/events/roster_view.dart';
import 'views/events/scanner_view.dart';
import 'views/feed/compose_post_view.dart';
import 'views/feed/feed_view.dart';
import 'views/feed/post_detail_view.dart';
import 'views/home/home_view.dart';
import 'views/home/search_view.dart';
import 'views/notifications/notifications_view.dart';
import 'views/onboarding/onboarding_view.dart';
import 'views/profile/builder_setup_view.dart';
import 'views/profile/edit_profile_view.dart';
import 'views/profile/followed_view.dart';
import 'views/profile/history_view.dart';
import 'views/profile/profile_view.dart';
import 'views/profile/rsvps_view.dart';
import 'views/settings/settings_view.dart';
import 'views/shell/app_shell.dart';

GoRoute _appRoute(
  String path,
  Widget Function(GoRouterState) builder, {
  bool signedOutAllowed = false,
}) {
  return GoRoute(
    path: path,
    builder: (_, state) {
      final page = builder(state);
      return AppShell(
        location: state.uri.path,
        child: signedOutAllowed ? page : _SignedInOnly(child: page),
      );
    },
  );
}

/// Member pages read the signed-in profile directly. Right after sign-out the
/// old page can still be on screen for a frame (or a route transition) before
/// the router moves to Login; render nothing then instead of crashing.
class _SignedInOnly extends StatelessWidget {
  const _SignedInOnly({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      context.app.me == null ? const SizedBox.shrink() : child;
}

/// `/event/<id>` only — not host pages such as `/event/<id>/roster`.
final _eventListing = RegExp(r'^/event/[^/]+$');

/// Sends a signed-out visitor to Login, remembering where they were going.
String _loginReturningTo(Uri target) {
  final from = _safeReturnPath(target.toString());
  if (from == null || from == '/home') return '/login';
  return Uri(path: '/login', queryParameters: {'from': from}).toString();
}

/// Only in-app paths are allowed as a return target (no other sites, no
/// returning to the sign-in screens themselves).
String? _safeReturnPath(String? from) {
  if (from == null || !from.startsWith('/') || from.startsWith('//')) {
    return null;
  }
  final path = Uri.tryParse(from)?.path ?? '';
  if (path == '/login' || path == '/recover' || path == '/onboarding') {
    return null;
  }
  return from;
}

GoRouter buildRouter(AppController app) {
  return GoRouter(
    initialLocation: '/home',
    refreshListenable: app,
    redirect: (context, state) {
      final path = state.uri.path;
      final publicPaths = {'/login', '/recover'};
      final me = app.me;
      if (me == null) {
        if (publicPaths.contains(path)) return null;
        // Public event listings support signed-out viewing in the local demo.
        // Firebase only serves event data to signed-in members, so a shared
        // link goes through Login and comes back. Host pages (roster, scan,
        // edit…) always need an account.
        if (_eventListing.hasMatch(path) && !app.auth.firebaseEnabled) {
          return null;
        }
        return _loginReturningTo(state.uri);
      }
      // Returning users skip completed setup.
      if (!me.onboardingComplete) {
        return path == '/onboarding' ? null : '/onboarding';
      }
      if (publicPaths.contains(path) || path == '/onboarding') {
        return _safeReturnPath(state.uri.queryParameters['from']) ?? '/home';
      }
      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (_, _) => const LoginView()),
      GoRoute(path: '/recover', builder: (_, _) => const RecoveryView()),
      GoRoute(path: '/onboarding', builder: (_, _) => const OnboardingView()),
      _appRoute('/home', (_) => const HomeView()),
      _appRoute('/feed', (_) => const FeedView()),
      _appRoute('/profile', (_) => const ProfileView()),
      _appRoute('/settings', (_) => const SettingsView()),
      _appRoute('/search', (_) => const SearchView()),
      _appRoute('/create', (_) => const EventFormView()),
      _appRoute('/event/:id',
          (s) => EventDetailView(eventId: s.pathParameters['id']!),
          signedOutAllowed: true),
      _appRoute('/event/:id/edit',
          (s) => EventFormView(eventId: s.pathParameters['id'])),
      _appRoute('/event/:id/invites',
          (s) => InvitesView(eventId: s.pathParameters['id']!)),
      _appRoute('/event/:id/roster',
          (s) => RosterView(eventId: s.pathParameters['id']!)),
      _appRoute('/event/:id/scan',
          (s) => ScannerView(eventId: s.pathParameters['id']!)),
      _appRoute('/event/:id/analytics',
          (s) => AnalyticsView(eventId: s.pathParameters['id']!)),
      _appRoute('/event/:id/reviews',
          (s) => ReviewsView(eventId: s.pathParameters['id']!)),
      _appRoute('/pass/:eventId',
          (s) => PassView(eventId: s.pathParameters['eventId']!)),
      _appRoute('/compose',
          (s) => ComposePostView(initialEventId: s.uri.queryParameters['event'])),
      _appRoute('/post/:id',
          (s) => PostDetailView(postId: s.pathParameters['id']!)),
      _appRoute('/user/:id',
          (s) => ProfileView(userId: s.pathParameters['id'])),
      _appRoute('/rsvps', (_) => const RsvpsView()),
      _appRoute('/history', (_) => const HistoryView()),
      _appRoute('/followed', (_) => const FollowedView()),
      _appRoute('/edit-profile', (_) => const EditProfileView()),
      _appRoute('/builder-setup', (_) => const BuilderSetupView()),
      _appRoute('/notifications', (_) => const NotificationsView()),
      _appRoute('/admin', (_) => const AdminView()),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(child: Text('Page not found: ${state.uri.path}')),
    ),
  );
}
