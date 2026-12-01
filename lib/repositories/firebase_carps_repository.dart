import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../models/carps_models.dart';
import 'carps_firestore_codec.dart';
import 'carps_repository.dart';

/// Firestore-backed cache for the synchronous CARPS service API.
class FirebaseCarpsRepository extends CarpsRepository {
  FirebaseCarpsRepository({required this._firestore});

  final FirebaseFirestore _firestore;
  final CarpsFirestoreCodec _codec = const CarpsFirestoreCodec();

  final Map<String, UserProfile> _users = {};
  final Map<String, CarpsEvent> _events = {};
  final Map<String, Invitation> _invitations = {};
  final Map<String, Registration> _registrations = {};
  final Map<String, GuestPass> _passes = {};
  final Map<String, Attendance> _attendance = {};
  final Map<String, ExperiencePost> _posts = {};
  final Map<String, EventReview> _reviews = {};
  final Map<String, AppNotification> _notifications = {};
  final Map<String, SupportCase> _cases = {};
  final Map<String, EventStats> _stats = {};

  /// Events whose complete registration list was loaded through the hosting
  /// team's query in the current load, so a recount from the cache is exact.
  final Set<String> _teamRegistrationEvents = {};

  Future<void> _writeTail = Future<void>.value();
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _notificationSubscription;
  Completer<void>? _notificationFirstSnapshot;
  String? _persistenceError;

  /// A rejected write the sign-out flow has not been told about yet. Cleared
  /// by [flushPendingWrites] (after reporting it), [clearPersistenceError]
  /// (the person dismissed the banner), a successful [load] and [clear].
  String? _unflushedWriteFailure;
  String? _activeUserId;
  String _activeEmail = '';

  /// Bumped by every [load] and by [clear]. Results and errors from an older
  /// generation are discarded so a sign-out (or a newer load) can never be
  /// refilled with stale data or a stale error.
  int _loadGeneration = 0;
  Future<void>? _currentLoad;

  @override
  String? get persistenceError => _persistenceError;

  @override
  void clearPersistenceError() {
    _unflushedWriteFailure = null;
    if (_persistenceError == null) return;
    _persistenceError = null;
    notifyListeners();
  }

  /// Loads public data and the signed-in user's private or event-scoped data.
  ///
  /// Other people's registrations are loaded only for events the user hosts
  /// or co-hosts; other people's attendance only for those events and for
  /// events the user attended. Everyone else gets counts from [eventStats].
  ///
  /// If [clear] runs while this is in flight, the results are discarded and
  /// this throws a [StateError] without recording a persistence error. If a
  /// newer [load] for the same user starts, this completes with that load.
  Future<void> load({required String userId, required String email}) {
    final generation = ++_loadGeneration;
    final future = _runLoad(generation, userId, email);
    _currentLoad = future;
    return future;
  }

  bool _isCurrent(int generation) => generation == _loadGeneration;

  Future<void> _runLoad(int generation, String userId, String email) async {
    try {
      await _loadGenerationData(generation, userId, email);
    } catch (error) {
      if (_isCurrent(generation)) rethrow;
      // Superseded: never surface a stale result or error.
      final newer = _currentLoad;
      if (_activeUserId == userId && newer != null) return newer;
      throw StateError('Signed out before the account finished loading.');
    }
    if (!_isCurrent(generation)) {
      final newer = _currentLoad;
      if (_activeUserId == userId && newer != null) return newer;
      throw StateError('Signed out before the account finished loading.');
    }
  }

  void _ensureCurrent(int generation) {
    if (!_isCurrent(generation)) throw const _StaleLoad();
  }

  Future<void> _loadGenerationData(
    int generation,
    String userId,
    String email,
  ) async {
    _activeUserId = userId;
    _activeEmail = email;
    _clearCache(notify: false);
    await _stopNotificationListener();
    _ensureCurrent(generation);
    final registrationNotes = <String, String>{};
    final fetchedStats = <String, EventStats>{};
    final teamRegistrationEvents = <String>{};
    var loadSucceeded = false;

    try {
      final accessSnapshotFuture = _firestore
          .collection('eventAccess')
          .where('userId', isEqualTo: userId)
          .get();
      await Future.wait([
        _load(
          generation,
          _firestore.collection('profiles'),
          (data) =>
              _codec.decodeUser(data, email: data['id'] == userId ? email : ''),
          (value) => _users[value.id] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('events')
              .where('visibility', isEqualTo: EventVisibility.public.name),
          _codec.decodeEvent,
          (value) => _events[value.id] = value,
        ),
        _load(
          generation,
          _firestore.collection('events').where('hostId', isEqualTo: userId),
          _codec.decodeEvent,
          (value) => _events[value.id] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('events')
              .where('coHostIds', arrayContains: userId),
          _codec.decodeEvent,
          (value) => _events[value.id] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('invitations')
              .where('inviteeId', isEqualTo: userId),
          _codec.decodeInvitation,
          (value) => _invitations[value.id] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('invitations')
              .where('invitedById', isEqualTo: userId),
          _codec.decodeInvitation,
          (value) => _invitations[value.id] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('registrations')
              .where('userId', isEqualTo: userId),
          _codec.decodeRegistration,
          (value) => _registrations[value.id] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('attendance')
              .where('userId', isEqualTo: userId),
          _codec.decodeAttendance,
          (value) =>
              _attendance[_attendanceId(value.eventId, value.userId)] = value,
        ),
        _load(
          generation,
          _firestore
              .collection('registrationNotes')
              .where('userId', isEqualTo: userId),
          (data) => MapEntry(
            data['registrationId'] as String,
            data['note'] as String,
          ),
          (value) => registrationNotes[value.key] = value.value,
        ),
        accessSnapshotFuture.then((_) {}),
      ]);
      final accessSnapshot = await accessSnapshotFuture;
      _ensureCurrent(generation);
      final linkedEventIds = <String>{
        for (final document in accessSnapshot.docs)
          if (document.data()['eventId'] case final String eventId) eventId,
        ..._invitations.values.map((value) => value.eventId),
        ..._registrations.values.map((value) => value.eventId),
        ..._attendance.values.map((value) => value.eventId),
      };
      await _runConcurrent([
        for (final eventId in linkedEventIds)
          if (!_events.containsKey(eventId))
            () async {
              final snapshot = await _firestore
                  .collection('events')
                  .doc(eventId)
                  .get();
              if (!_isCurrent(generation)) return;
              final data = snapshot.data();
              if (snapshot.exists && data != null) {
                final event = _codec.decodeEvent(data);
                _events[event.id] = event;
              }
            },
      ]);
      _ensureCurrent(generation);

      final eventIds = _events.values.toList(growable: false);
      final eventLoads = <Future<void> Function()>[];
      for (final event in eventIds) {
        final isTeam = event.isHostingTeam(userId);
        // Own attendance was loaded above, so this is known here.
        final attended = _hasAttendance(event.id, userId);
        final canReadSocial = !event.isPrivate || isTeam || attended;

        if (isTeam) {
          eventLoads.add(
            () => _load(
              generation,
              _firestore
                  .collection('invitations')
                  .where('eventId', isEqualTo: event.id),
              _codec.decodeInvitation,
              (value) => _invitations[value.id] = value,
            ),
          );
          // Full roster: hosting team only (registrants see their own,
          // loaded above).
          eventLoads.add(() async {
            await _load(
              generation,
              _firestore
                  .collection('registrations')
                  .where('eventId', isEqualTo: event.id),
              _codec.decodeRegistration,
              (value) => _registrations[value.id] = value,
            );
            teamRegistrationEvents.add(event.id);
          });
          eventLoads.add(
            () => _load(
              generation,
              _firestore
                  .collection('registrationNotes')
                  .where('eventId', isEqualTo: event.id),
              (data) => MapEntry(
                data['registrationId'] as String,
                data['note'] as String,
              ),
              (value) => registrationNotes[value.key] = value.value,
            ),
          );
          eventLoads.add(
            () => _load(
              generation,
              _firestore
                  .collection('passes')
                  .where('eventId', isEqualTo: event.id),
              _codec.decodePass,
              (value) => _passes[value.id] = value,
            ),
          );
        }
        // Arrival roster: hosting team and fellow checked-in attendees
        // (tagging). Everyone else only has their own record.
        if (isTeam || attended) {
          eventLoads.add(
            () => _load(
              generation,
              _firestore
                  .collection('attendance')
                  .where('eventId', isEqualTo: event.id),
              _codec.decodeAttendance,
              (value) =>
                  _attendance[_attendanceId(value.eventId, value.userId)] =
                      value,
            ),
          );
        }
        if (canReadSocial) {
          eventLoads.add(
            () => _load(
              generation,
              _firestore
                  .collection('posts')
                  .where('eventId', isEqualTo: event.id),
              _codec.decodePost,
              (value) => _posts[value.id] = value,
            ),
          );
          eventLoads.add(
            () => _load(
              generation,
              _firestore
                  .collection('reviews')
                  .where('eventId', isEqualTo: event.id),
              _codec.decodeReview,
              (value) => _reviews[value.id] = value,
            ),
          );
        }
        eventLoads.add(
          () => _fetchEventStats(generation, event.id, fetchedStats),
        );
      }
      await _runConcurrent(eventLoads);
      _ensureCurrent(generation);

      final accountLoads = <Future<void>>[
        _load(
          generation,
          _firestore.collection('passes').where('userId', isEqualTo: userId),
          _codec.decodePass,
          (value) => _passes[value.id] = value,
        ),
        _watchNotifications(generation, userId),
        _load(
          generation,
          _firestore.collection('cases').where('reporterId', isEqualTo: userId),
          _codec.decodeCase,
          (value) => _cases[value.id] = value,
        ),
      ];
      if (_users[userId]?.isAdmin ?? false) {
        accountLoads.add(
          _load(
            generation,
            _firestore
                .collection('cases')
                .where('assignedAdminId', isEqualTo: userId),
            _codec.decodeCase,
            (value) => _cases[value.id] = value,
          ),
        );
      }
      await Future.wait(accountLoads);
      _ensureCurrent(generation);
      for (final registration in _registrations.values.toList()) {
        final note = registrationNotes[registration.id];
        if (note != null) {
          _registrations[registration.id] = registration.copyWith(note: note);
        }
      }
      _stats.addAll(fetchedStats);
      _teamRegistrationEvents.addAll(teamRegistrationEvents);
      for (final eventId in teamRegistrationEvents) {
        final recount = _recount(eventId);
        final stored = fetchedStats[eventId];
        if (stored == null ? recount.isEmpty : stored.sameCounts(recount)) {
          continue;
        }
        _stats[eventId] = recount;
        _publishStatsRecount(recount);
      }
      clearPersistenceError();
      notifyListeners();
      loadSucceeded = true;
    } on FirebaseException catch (error) {
      if (_isCurrent(generation)) {
        _recordPersistenceError(error.message ?? error.code);
      }
      rethrow;
    } finally {
      if (!loadSucceeded && _isCurrent(generation)) {
        await _stopNotificationListener();
      }
    }
  }

  /// Reads `eventStats/{eventId}`. Never fails the load: the counts are a
  /// convenience and the collection may be missing (for example before the
  /// rules that allow it are deployed).
  Future<void> _fetchEventStats(
    int generation,
    String eventId,
    Map<String, EventStats> into,
  ) async {
    try {
      final snapshot = await _firestore
          .collection('eventStats')
          .doc(eventId)
          .get();
      if (!_isCurrent(generation)) return;
      final data = snapshot.data();
      if (snapshot.exists && data != null) {
        into[eventId] = _codec.decodeEventStats(data);
      }
    } catch (error) {
      debugPrint('CARPS: could not read event stats for $eventId: $error');
    }
  }

  Future<void> _watchNotifications(int generation, String userId) {
    if (!_isCurrent(generation)) return Future<void>.value();
    final firstSnapshot = Completer<void>();
    _notificationFirstSnapshot = firstSnapshot;
    _notificationSubscription = _firestore
        .collection('notifications')
        .where('userId', isEqualTo: userId)
        .snapshots()
        .listen(
          (snapshot) {
            if (!_isCurrent(generation) || _activeUserId != userId) {
              if (!firstSnapshot.isCompleted) {
                firstSnapshot.completeError(
                  StateError('Notification listener lost its signed-in user.'),
                );
              }
              return;
            }
            try {
              final notifications = snapshot.docs.map((document) {
                final notification = _codec.decodeNotification(document.data());
                return MapEntry(notification.id, notification);
              }).toList();
              _notifications
                ..clear()
                ..addEntries(notifications);
            } catch (error, stackTrace) {
              if (!firstSnapshot.isCompleted) {
                firstSnapshot.completeError(error, stackTrace);
              } else {
                _recordPersistenceError(
                  'Could not decode Firestore notifications: $error',
                );
              }
              return;
            }
            notifyListeners();
            if (!firstSnapshot.isCompleted) firstSnapshot.complete();
          },
          onError: (Object error) {
            if (!firstSnapshot.isCompleted) {
              firstSnapshot.completeError(error);
            } else if (_isCurrent(generation) && _activeUserId == userId) {
              final message = error is FirebaseException
                  ? error.message ?? error.code
                  : error.toString();
              _recordPersistenceError(message);
            }
          },
        );
    return firstSnapshot.future;
  }

  Future<void> _stopNotificationListener() async {
    final subscription = _notificationSubscription;
    _notificationSubscription = null;
    // A load waiting for the first snapshot must not hang once the listener
    // is gone; it then notices it is stale and discards its results.
    final firstSnapshot = _notificationFirstSnapshot;
    _notificationFirstSnapshot = null;
    if (firstSnapshot != null && !firstSnapshot.isCompleted) {
      firstSnapshot.complete();
    }
    await subscription?.cancel();
  }

  @override
  Future<void> refresh() {
    final userId = _activeUserId;
    if (userId == null) {
      throw StateError(
        'Cannot refresh Firebase data without a signed-in user.',
      );
    }
    return load(userId: userId, email: _activeEmail);
  }

  Future<void> _runConcurrent(List<Future<void> Function()> tasks) async {
    const maxConcurrent = 12;
    for (var start = 0; start < tasks.length; start += maxConcurrent) {
      await Future.wait(
        tasks.skip(start).take(maxConcurrent).map((task) => task()),
      );
    }
  }

  Future<void> _load<T>(
    int generation,
    Query<Map<String, dynamic>> query,
    T Function(Map<String, dynamic>) decode,
    void Function(T) cache,
  ) async {
    final snapshot = await query.get();
    // A sign-out or newer load happened meanwhile: drop these results.
    if (!_isCurrent(generation)) return;
    for (final document in snapshot.docs) {
      cache(decode(document.data()));
    }
  }

  @override
  void clear() {
    _loadGeneration++;
    _currentLoad = null;
    _activeUserId = null;
    _activeEmail = '';
    unawaited(_stopNotificationListener());
    _persistenceError = null;
    _unflushedWriteFailure = null;
    _clearCache(notify: true);
  }

  void _clearCache({required bool notify}) {
    _users.clear();
    _events.clear();
    _invitations.clear();
    _registrations.clear();
    _passes.clear();
    _attendance.clear();
    _posts.clear();
    _reviews.clear();
    _notifications.clear();
    _cases.clear();
    _stats.clear();
    _teamRegistrationEvents.clear();
    if (notify) notifyListeners();
  }

  bool _hasAttendance(String eventId, String userId) => _attendance.values.any(
    (record) => record.eventId == eventId && record.userId == userId,
  );

  // ---------------------------------------------------------------------------
  // Event stats (name-free aggregates for non-hosts)
  // ---------------------------------------------------------------------------

  @override
  EventStats? eventStats(String eventId) => _stats[eventId];

  EventStats _recount(String eventId) => EventStats.fromRegistrations(
    eventId,
    _registrations.values,
    (userId) => _users[userId],
  );

  /// After a registration change by the active user is accepted, keeps the
  /// stats in step: a full recount when the user is on the hosting team and
  /// holds the whole roster, otherwise a +1/-1 delta for their own
  /// registration. Returns the stats write to run once the registration
  /// write succeeded, or null when there is nothing to publish.
  void Function()? _statsUpdateFor(
    Registration? previous,
    Registration value,
  ) {
    final userId = _activeUserId;
    if (userId == null) return null;
    final eventId = value.eventId;
    final event = _events[eventId];
    if (event != null && event.isHostingTeam(userId)) {
      if (!_teamRegistrationEvents.contains(eventId)) return null;
      _stats[eventId] = _recount(eventId);
      return () {
        // Recount at send time so back-to-back decisions publish the latest
        // roster; skip if the session changed meanwhile.
        if (_activeUserId != userId ||
            !_teamRegistrationEvents.contains(eventId)) {
          return;
        }
        final recount = _recount(eventId);
        _stats[eventId] = recount;
        _publishStatsRecount(recount);
      };
    }
    if (value.userId != userId) return null;
    final going =
        (value.status == RegistrationStatus.approved ? 1 : 0) -
        (previous?.status == RegistrationStatus.approved ? 1 : 0);
    final interests =
        (value.isActive ? 1 : 0) - ((previous?.isActive ?? false) ? 1 : 0);
    if (going == 0 && interests == 0) return null;
    final interestNames = _users[userId]?.interests ?? const <String>[];
    _stats[eventId] = (_stats[eventId] ?? EventStats(eventId: eventId))
        .applyDelta(
          going: going,
          interests: interests,
          interestNames: interestNames,
        );
    return () {
      if (_activeUserId != userId) return;
      _publishStats(
        eventId,
        () => _firestore
            .collection('eventStats')
            .doc(eventId)
            .set(
              _codec.encodeEventStatsDelta(
                eventId: eventId,
                going: going,
                interests: interests,
                interestNames: interestNames,
              ),
              SetOptions(merge: true),
            ),
      );
    };
  }

  void _publishStatsRecount(EventStats stats) {
    _publishStats(
      stats.eventId,
      () => _firestore
          .collection('eventStats')
          .doc(stats.eventId)
          .set(_codec.encodeEventStats(stats)),
    );
  }

  /// Fire-and-forget: stats are a convenience, so a failure is only logged.
  /// It never blocks other writes, never reaches [persistenceError] and is
  /// never reported by [flushPendingWrites].
  void _publishStats(String eventId, Future<void> Function() write) {
    unawaited(
      Future<void>.sync(write).catchError((Object error) {
        debugPrint('CARPS: could not update event stats for $eventId: $error');
      }),
    );
  }

  @override
  String nextId(String prefix) =>
      '${prefix}_${_firestore.collection('_ids').doc().id}';

  @override
  List<UserProfile> get users => List.unmodifiable(_users.values);
  @override
  UserProfile? user(String id) => _users[id];
  @override
  void saveUser(UserProfile value) {
    final previous = _users[value.id];
    _users[value.id] = value;
    notifyListeners();
    _enqueue(() async {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('profiles').doc(value.id),
        _codec.encodeUser(value),
      );
      if (previous != null && previous.username != value.username) {
        batch.delete(_firestore.collection('usernames').doc(previous.username));
      }
      batch.set(_firestore.collection('usernames').doc(value.username), {
        'userId': value.id,
      });
      await batch.commit();
    });
  }

  @override
  List<CarpsEvent> get events => List.unmodifiable(_events.values);
  @override
  CarpsEvent? event(String id) => _events[id];
  @override
  void saveEvent(CarpsEvent value) {
    _events[value.id] = value;
    notifyListeners();
    _write('events', value.id, _codec.encodeEvent(value));
  }

  @override
  List<Invitation> get invitations => List.unmodifiable(_invitations.values);
  @override
  void saveInvitation(Invitation value) {
    _invitations[value.id] = value;
    notifyListeners();
    _enqueue(() async {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('invitations').doc(value.id),
        _codec.encodeInvitation(value),
      );
      batch.set(
        _firestore
            .collection('eventAccess')
            .doc(_eventAccessId(value.eventId, value.inviteeId)),
        {
          'eventId': value.eventId,
          'userId': value.inviteeId,
          'invitationId': value.id,
        },
        SetOptions(merge: true),
      );
      await batch.commit();
    });
  }

  @override
  List<Registration> get registrations =>
      List.unmodifiable(_registrations.values);
  @override
  void saveRegistration(Registration value) {
    final previous = _registrations[value.id];
    _registrations[value.id] = value;
    final publishStats = _statsUpdateFor(previous, value);
    notifyListeners();
    _enqueue(onSuccess: publishStats, () async {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('registrations').doc(value.id),
        _codec.encodeRegistration(value),
      );
      batch.set(
        _firestore.collection('registrationNotes').doc(value.id),
        _registrationNoteData(value),
      );
      batch.set(
        _firestore
            .collection('eventAccess')
            .doc(_eventAccessId(value.eventId, value.userId)),
        {
          'eventId': value.eventId,
          'userId': value.userId,
          'registrationId': value.id,
        },
        SetOptions(merge: true),
      );
      await batch.commit();
    });
  }

  @override
  void saveApprovedRegistration(Registration registration, GuestPass pass) {
    final previous = _registrations[registration.id];
    _registrations[registration.id] = registration;
    _passes[pass.id] = pass;
    final publishStats = _statsUpdateFor(previous, registration);
    notifyListeners();
    _enqueue(onSuccess: publishStats, () async {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('passes').doc(pass.id),
        _codec.encodePass(pass),
      );
      batch.set(
        _firestore.collection('registrations').doc(registration.id),
        _codec.encodeRegistration(registration),
      );
      batch.set(
        _firestore.collection('registrationNotes').doc(registration.id),
        _registrationNoteData(registration),
      );
      batch.set(
        _firestore
            .collection('eventAccess')
            .doc(_eventAccessId(registration.eventId, registration.userId)),
        {
          'eventId': registration.eventId,
          'userId': registration.userId,
          'registrationId': registration.id,
        },
        SetOptions(merge: true),
      );
      await batch.commit();
    });
  }

  @override
  List<GuestPass> get passes => List.unmodifiable(_passes.values);
  @override
  GuestPass? passByToken(String token) {
    for (final value in _passes.values) {
      if (value.token == token) return value;
    }
    return null;
  }

  @override
  void savePass(GuestPass value) {
    _passes[value.id] = value;
    notifyListeners();
    _write('passes', value.id, _codec.encodePass(value));
  }

  @override
  List<Attendance> get attendance => List.unmodifiable(_attendance.values);
  @override
  void saveAttendance(Attendance value) {
    final id = _attendanceId(value.eventId, value.userId);
    _attendance[id] = value;
    notifyListeners();
    _write('attendance', id, _codec.encodeAttendance(value));
  }

  @override
  void resolveAttendanceCorrection(
    SupportCase supportCase,
    Attendance? record,
  ) {
    if (record != null) {
      _attendance[_attendanceId(record.eventId, record.userId)] = record;
    }
    _cases[supportCase.id] = supportCase;
    notifyListeners();
    _enqueue(() async {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('cases').doc(supportCase.id),
        _codec.encodeCase(supportCase),
      );
      if (record != null) {
        batch.set(
          _firestore
              .collection('attendance')
              .doc(_attendanceId(record.eventId, record.userId)),
          _codec.encodeAttendance(record),
        );
      }
      await batch.commit();
    });
  }

  @override
  List<ExperiencePost> get posts => List.unmodifiable(_posts.values);
  @override
  ExperiencePost? post(String id) => _posts[id];
  @override
  void savePost(ExperiencePost value) {
    _posts[value.id] = value;
    notifyListeners();
    _write('posts', value.id, _codec.encodePost(value));
  }

  @override
  void deletePost(String id) {
    _posts.remove(id);
    notifyListeners();
    _enqueue(() async {
      await _firestore.collection('posts').doc(id).delete();
    });
  }

  @override
  List<EventReview> get reviews => List.unmodifiable(_reviews.values);
  @override
  void saveReview(EventReview value) {
    _reviews[value.id] = value;
    notifyListeners();
    _write('reviews', value.id, _codec.encodeReview(value));
  }

  @override
  List<AppNotification> get notifications =>
      List.unmodifiable(_notifications.values);
  @override
  void saveNotification(AppNotification value) {
    _notifications[value.id] = value;
    notifyListeners();
    _write('notifications', value.id, _codec.encodeNotification(value));
  }

  @override
  List<SupportCase> get cases => List.unmodifiable(_cases.values);
  @override
  void saveCase(SupportCase value) {
    _cases[value.id] = value;
    notifyListeners();
    _write('cases', value.id, _codec.encodeCase(value));
  }

  void _write(String collection, String id, Map<String, Object?> data) {
    _enqueue(() async {
      await _firestore.collection(collection).doc(id).set(data);
    });
  }

  /// Queues [write] after earlier writes. A success never clears an earlier
  /// failure: the error stays until the person dismisses it
  /// ([clearPersistenceError]), a [load] succeeds, or [clear] runs.
  /// [onSuccess] runs only once [write] reached the server.
  void _enqueue(Future<void> Function() write, {void Function()? onSuccess}) {
    final userId = _activeUserId;
    _writeTail = _writeTail.then((_) async {
      try {
        await write();
      } on FirebaseException catch (error) {
        _recordWriteFailure(userId, error.message ?? error.code);
        return;
      } catch (error) {
        // Keep the queue alive whatever went wrong.
        _recordWriteFailure(userId, error.toString());
        return;
      }
      onSuccess?.call();
    });
  }

  void _recordWriteFailure(String? userId, String message) {
    if (userId == null || userId != _activeUserId) {
      // The session that made this change has signed out; do not show its
      // error to whoever is on screen now.
      debugPrint('CARPS: write from a previous session failed: $message');
      return;
    }
    _unflushedWriteFailure = message;
    _recordPersistenceError(message);
  }

  /// Waits for queued writes to reach the server.
  ///
  /// Throws a [StateError]:
  /// - `'Some changes have not reached the server yet.'` when they are still
  ///   pending after [timeout] (for example offline). Firestore keeps them
  ///   queued and retries when the connection returns; after a sign-out the
  ///   server will reject them, and that failure is only logged.
  /// - `'Firestore write failed: <reason>'` when a write was rejected since
  ///   the last flush, [clearPersistenceError], successful [load] or
  ///   [clear]. Reporting it here resets it, so the next flush passes.
  ///
  /// Event stats writes are not tracked here (see [eventStats]).
  Future<void> flushPendingWrites({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    try {
      await _writeTail.timeout(timeout);
    } on TimeoutException {
      throw StateError('Some changes have not reached the server yet.');
    }
    final failure = _unflushedWriteFailure;
    if (failure != null) {
      _unflushedWriteFailure = null;
      throw StateError('Firestore write failed: $failure');
    }
  }

  void _recordPersistenceError(String message) {
    _persistenceError = message;
    notifyListeners();
  }

  static String _attendanceId(String eventId, String userId) =>
      '${eventId}_$userId';

  static String _eventAccessId(String eventId, String userId) =>
      '${eventId}_$userId';

  static Map<String, Object?> _registrationNoteData(Registration value) => {
    'registrationId': value.id,
    'eventId': value.eventId,
    'userId': value.userId,
    'note': value.note,
  };
}

/// Thrown inside a load that a newer load or [FirebaseCarpsRepository.clear]
/// superseded; never escapes [FirebaseCarpsRepository.load].
class _StaleLoad implements Exception {
  const _StaleLoad();
}
