import 'package:flutter/foundation.dart';

import '../models/carps_models.dart';

/// Storage boundary for CARPS.
///
/// Views read through DataController and invoke feature Controllers. The
/// Controllers coordinate use cases with domain services, which enforce
/// product rules before writes reach this repository. Implementations keep a local cache for the
/// synchronous reads below and persist writes to their backing store.
///
/// The repository notifies listeners after every write so the UI rebuilds.
abstract class CarpsRepository extends ChangeNotifier {
  /// Clears the local cache without deleting records from a remote store.
  void clear();

  /// Refreshes the local cache from the backing store when supported.
  Future<void> refresh() async {}

  /// Last remote persistence failure, if any. Mock repositories have none.
  String? get persistenceError => null;

  void clearPersistenceError() {}

  // Users
  List<UserProfile> get users;
  UserProfile? user(String id);
  void saveUser(UserProfile user);

  // Events
  List<CarpsEvent> get events;
  CarpsEvent? event(String id);
  void saveEvent(CarpsEvent event);

  // Invitations (co-host and private guest invitations are distinct kinds)
  List<Invitation> get invitations;
  void saveInvitation(Invitation invitation);
  void saveCoHostAcceptance(Invitation invitation, CarpsEvent event);

  // Registrations: one record per guest per event, shared by guest and host.
  List<Registration> get registrations;
  void saveRegistration(Registration registration);
  void saveApprovedRegistration(Registration registration, GuestPass pass) {
    savePass(pass);
    saveRegistration(registration);
  }

  /// Name-free aggregate counts for an event (`eventStats/{eventId}`), or
  /// null when none are known. Remote repositories only load other people's
  /// registrations for the hosting team, so services use this for counts
  /// shown to everyone else. The mock repository holds every registration
  /// locally and returns null (callers fall back to [registrations]).
  EventStats? eventStats(String eventId) => null;

  // Passes
  List<GuestPass> get passes;
  GuestPass? passByToken(String token);
  void savePass(GuestPass pass);

  // Attendance (created only by a valid first scan)
  List<Attendance> get attendance;
  void saveAttendance(Attendance record);
  void resolveAttendanceCorrection(
    SupportCase supportCase,
    Attendance? record,
  ) {
    if (record != null) saveAttendance(record);
    saveCase(supportCase);
  }

  // Posts
  List<ExperiencePost> get posts;
  ExperiencePost? post(String id);
  void savePost(ExperiencePost post);
  void deletePost(String id);

  // Reviews
  List<EventReview> get reviews;
  void saveReview(EventReview review);

  // Notifications
  List<AppNotification> get notifications;
  void saveNotification(AppNotification notification);

  // Support cases
  List<SupportCase> get cases;
  void saveCase(SupportCase supportCase);

  /// Monotonic id helper so the mock and tests produce stable ids.
  String nextId(String prefix);
}

/// Aggregate, name-free registration counts for one event.
///
/// Stored at `eventStats/{eventId}` so guests can see "spots left" and
/// interest-based social proof without reading other people's registrations.
@immutable
class EventStats {
  const EventStats({
    required this.eventId,
    this.going = 0,
    this.interestCounts = const {},
    this.updatedAt,
  });

  /// Recounts from a complete set of registrations (hosting team only).
  ///
  /// [registrations] may include other events; only [eventId] is counted.
  /// Each registrant's interests are counted once per active registration.
  factory EventStats.fromRegistrations(
    String eventId,
    Iterable<Registration> registrations,
    UserProfile? Function(String userId) userLookup,
  ) {
    var going = 0;
    final interestCounts = <String, int>{};
    for (final registration in registrations) {
      if (registration.eventId != eventId) continue;
      if (registration.status == RegistrationStatus.approved) going++;
      if (!registration.isActive) continue;
      final interests = userLookup(registration.userId)?.interests ?? const [];
      for (final interest in interests.toSet()) {
        interestCounts[interest] = (interestCounts[interest] ?? 0) + 1;
      }
    }
    return EventStats(
      eventId: eventId,
      going: going,
      interestCounts: Map.unmodifiable(interestCounts),
    );
  }

  final String eventId;

  /// Approved registrations (people holding a pass).
  final int going;

  /// Active (pending or approved) registrants per interest, the viewer
  /// included when they have an active registration.
  final Map<String, int> interestCounts;

  /// Server time of the last change, when known.
  final DateTime? updatedAt;

  int interestCount(String interest) => interestCounts[interest] ?? 0;

  bool get isEmpty =>
      going == 0 && interestCounts.values.every((count) => count == 0);

  /// Whether both hold the same counts (ignores [updatedAt]).
  bool sameCounts(EventStats other) {
    if (eventId != other.eventId || going != other.going) return false;
    final keys = {...interestCounts.keys, ...other.interestCounts.keys};
    return keys.every((key) => interestCount(key) == other.interestCount(key));
  }

  EventStats applyDelta({
    int going = 0,
    int interests = 0,
    Iterable<String> interestNames = const [],
  }) {
    final counts = Map<String, int>.of(interestCounts);
    if (interests != 0) {
      for (final interest in interestNames.toSet()) {
        final next = (counts[interest] ?? 0) + interests;
        counts[interest] = next < 0 ? 0 : next;
      }
    }
    final nextGoing = this.going + going;
    return EventStats(
      eventId: eventId,
      going: nextGoing < 0 ? 0 : nextGoing,
      interestCounts: Map.unmodifiable(counts),
      updatedAt: updatedAt,
    );
  }
}
