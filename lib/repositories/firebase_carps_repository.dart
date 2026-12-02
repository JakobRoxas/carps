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
  final Set<String> _pendingEventCreations = {};

  Future<void> _writeTail = Future<void>.value();
  final Map<String, StreamSubscription<dynamic>> _subscriptions = {};
  final Map<String, Completer<void>> _subscriptionReady = {};
  final Map<String, _QuerySource> _querySources = {};
  final Map<String, String> _registrationNotes = {};
  Future<void> _scopeSyncTail = Future<void>.value();
  bool _scopeSyncScheduled = false;
  bool _initialLoadInProgress = false;
  bool _scopeSyncRequested = false;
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
    _initialLoadInProgress = true;
    _scopeSyncRequested = false;
    _scopeSyncScheduled = false;
    await _stopAllListeners();
    _ensureCurrent(generation);
    _activeUserId = userId;
    _activeEmail = email;
    _clearCache(notify: false);
    var loadSucceeded = false;

    try {
      await Future.wait([
        _load(
          generation,
          'base:profiles',
          'profiles',
          _firestore.collection('profiles'),
        ),
        _load(
          generation,
          'base:events:public',
          'events',
          _firestore
              .collection('events')
              .where('visibility', isEqualTo: EventVisibility.public.name),
        ),
        _load(
          generation,
          'base:events:host:$userId',
          'events',
          _firestore.collection('events').where('hostId', isEqualTo: userId),
        ),
        _load(
          generation,
          'base:events:cohost:$userId',
          'events',
          _firestore
              .collection('events')
              .where('coHostIds', arrayContains: userId),
        ),
        _load(
          generation,
          'base:invitations:invitee:$userId',
          'invitations',
          _firestore
              .collection('invitations')
              .where('inviteeId', isEqualTo: userId),
        ),
        _load(
          generation,
          'base:invitations:inviter:$userId',
          'invitations',
          _firestore
              .collection('invitations')
              .where('invitedById', isEqualTo: userId),
        ),
        _load(
          generation,
          'base:registrations:user:$userId',
          'registrations',
          _firestore
              .collection('registrations')
              .where('userId', isEqualTo: userId),
        ),
        _load(
          generation,
          'base:attendance:user:$userId',
          'attendance',
          _firestore
              .collection('attendance')
              .where('userId', isEqualTo: userId),
        ),
        _load(
          generation,
          'base:registrationNotes:user:$userId',
          'registrationNotes',
          _firestore
              .collection('registrationNotes')
              .where('userId', isEqualTo: userId),
        ),
        _load(
          generation,
          'base:eventAccess:user:$userId',
          'eventAccess',
          _firestore
              .collection('eventAccess')
              .where('userId', isEqualTo: userId),
        ),
      ]);
      _ensureCurrent(generation);
      if (_users[userId]?.isAdmin ?? false) {
        await _load(
          generation,
          'base:events:admin',
          'events',
          _firestore.collection('events'),
        );
      }
      _ensureCurrent(generation);
      _scopeSyncRequested = false;
      await _syncScopedListeners(generation, userId);
      _ensureCurrent(generation);
      _initialLoadInProgress = false;
      final syncAgain = _scopeSyncRequested;
      _scopeSyncRequested = false;

      for (final eventId in _teamRegistrationEvents) {
        final recount = _recount(eventId);
        final stored = _stats[eventId];
        if (stored == null ? recount.isEmpty : stored.sameCounts(recount)) {
          continue;
        }
        _stats[eventId] = recount;
        _publishStatsRecount(recount);
      }
      clearPersistenceError();
      notifyListeners();
      loadSucceeded = true;
      if (syncAgain) _scheduleScopeSync(generation, userId);
    } catch (error) {
      if (_isCurrent(generation)) {
        final message = error is FirebaseException
            ? error.message ?? error.code
            : error.toString();
        _recordPersistenceError(message);
      }
      rethrow;
    } finally {
      if (!loadSucceeded && _isCurrent(generation)) {
        _initialLoadInProgress = false;
        _scopeSyncRequested = false;
        await _stopAllListeners();
      }
    }
  }

  Future<void> _syncScopedListeners(int generation, String userId) async {
    if (!_isCurrent(generation) || _activeUserId != userId) return;
    final isAdmin = _users[userId]?.isAdmin ?? false;

    final linkedEventIds = <String>{
      for (final source in _querySources.values)
        if (source.collection == 'eventAccess')
          for (final data in source.documents.values)
            if (data['eventId'] case final String eventId) eventId,
      ..._invitations.values.map((value) => value.eventId),
      ..._registrations.values.map((value) => value.eventId),
      ..._attendance.values.map((value) => value.eventId),
    };
    final desiredEventDocuments = {
      for (final eventId in linkedEventIds)
        if (!_events.containsKey(eventId)) 'scope:event:$eventId',
    };
    await _stopListenersExcept('scope:event:', desiredEventDocuments);
    await Future.wait([
      for (final sourceKey in desiredEventDocuments)
        _watchDocument(
          generation,
          sourceKey,
          'events',
          _firestore.collection('events').doc(sourceKey.substring(12)),
        ),
    ]);
    if (!_isCurrent(generation) || _activeUserId != userId) return;

    final desiredQueries = <String, Future<void> Function()>{};
    final teamEvents = <String>{};
    for (final event in _events.values) {
      // Local cache visibility can precede the event's server commit.
      if (_pendingEventCreations.contains(event.id)) continue;
      final eventId = event.id;
      final isTeam = event.isHostingTeam(userId);
      final attended = _hasAttendance(eventId, userId);
      final canReadSocial =
          isAdmin ||
          (!event.isRemoved && (!event.isPrivate || isTeam || attended));

      if (isTeam) {
        teamEvents.add(eventId);
        desiredQueries['scope:invitations:$eventId'] = () => _watchQuery(
          generation,
          'scope:invitations:$eventId',
          'invitations',
          _firestore
              .collection('invitations')
              .where('eventId', isEqualTo: eventId),
        );
        desiredQueries['scope:registrations:$eventId'] = () => _watchQuery(
          generation,
          'scope:registrations:$eventId',
          'registrations',
          _firestore
              .collection('registrations')
              .where('eventId', isEqualTo: eventId),
        );
        desiredQueries['scope:registrationNotes:$eventId'] = () => _watchQuery(
          generation,
          'scope:registrationNotes:$eventId',
          'registrationNotes',
          _firestore
              .collection('registrationNotes')
              .where('eventId', isEqualTo: eventId),
        );
        desiredQueries['scope:passes:$eventId'] = () => _watchQuery(
          generation,
          'scope:passes:$eventId',
          'passes',
          _firestore.collection('passes').where('eventId', isEqualTo: eventId),
        );
      }

      if (isTeam || attended) {
        desiredQueries['scope:attendance:$eventId'] = () => _watchQuery(
          generation,
          'scope:attendance:$eventId',
          'attendance',
          _firestore
              .collection('attendance')
              .where('eventId', isEqualTo: eventId),
        );
      }
      if (canReadSocial) {
        desiredQueries['scope:posts:$eventId'] = () => _watchQuery(
          generation,
          'scope:posts:$eventId',
          'posts',
          _firestore.collection('posts').where('eventId', isEqualTo: eventId),
        );
        desiredQueries['scope:reviews:$eventId'] = () => _watchQuery(
          generation,
          'scope:reviews:$eventId',
          'reviews',
          _firestore.collection('reviews').where('eventId', isEqualTo: eventId),
        );
      }
      desiredQueries['scope:eventStats:$eventId'] = () => _watchDocument(
        generation,
        'scope:eventStats:$eventId',
        'eventStats',
        _firestore.collection('eventStats').doc(eventId),
        optional: true,
      );
    }

    _teamRegistrationEvents
      ..clear()
      ..addAll(teamEvents);
    await _stopListenersExcept(
      'scope:',
      desiredQueries.keys.toSet()..addAll(desiredEventDocuments),
    );
    await _runConcurrent(desiredQueries.values.toList());

    final currentUser = _users[userId];
    final caseQueries = <String, Future<void> Function()>{
      'base:cases:reporter:$userId': () => _watchQuery(
        generation,
        'base:cases:reporter:$userId',
        'cases',
        _firestore.collection('cases').where('reporterId', isEqualTo: userId),
      ),
    };
    if (currentUser?.isAdmin ?? false) {
      caseQueries['base:cases:admin:$userId'] = () => _watchQuery(
        generation,
        'base:cases:admin:$userId',
        'cases',
        _firestore
            .collection('cases')
            .where('assignedAdminId', isEqualTo: userId),
      );
    } else {
      await _stopListener('base:cases:admin:$userId');
    }
    await Future.wait([
      _watchQuery(
        generation,
        'base:passes:user:$userId',
        'passes',
        _firestore.collection('passes').where('userId', isEqualTo: userId),
      ),
      _watchQuery(
        generation,
        'base:notifications:user:$userId',
        'notifications',
        _firestore
            .collection('notifications')
            .where('userId', isEqualTo: userId),
      ),
      for (final watch in caseQueries.values) watch(),
    ]);
  }

  void _scheduleScopeSync(int generation, String userId) {
    if (!_isCurrent(generation)) return;
    if (_initialLoadInProgress) {
      // The load performs one authoritative scope sync after base data arrives.
      _scopeSyncRequested = true;
      return;
    }
    if (_scopeSyncScheduled) return;
    _scopeSyncScheduled = true;
    _scopeSyncTail = _scopeSyncTail
        .then((_) async {
          _scopeSyncScheduled = false;
          if (_isCurrent(generation) && _activeUserId == userId) {
            await _syncScopedListeners(generation, userId);
          }
        })
        .catchError((Object error, StackTrace stackTrace) {
          _scopeSyncScheduled = false;
          if (_isCurrent(generation) && _activeUserId == userId) {
            final message = error is FirebaseException
                ? error.message ?? error.code
                : error.toString();
            _recordPersistenceError(
              'Firestore sync failed (scoped listeners): $message',
            );
          }
        });
  }

  Future<void> _watchQuery(
    int generation,
    String sourceKey,
    String collection,
    Query<Map<String, dynamic>> query,
  ) {
    if (!_isCurrent(generation)) return Future<void>.value();
    final ready = _subscriptionReady[sourceKey];
    if (ready != null) return ready.future;

    final firstSnapshot = Completer<void>();
    _subscriptionReady[sourceKey] = firstSnapshot;
    _subscriptions[sourceKey] = query.snapshots().listen(
      (snapshot) {
        if (!_isCurrent(generation)) return;
        try {
          _replaceQuerySource(generation, sourceKey, collection, {
            for (final document in snapshot.docs) document.id: document.data(),
          });
          if (!firstSnapshot.isCompleted) firstSnapshot.complete();
        } catch (error, stackTrace) {
          _listenerFailed(
            generation,
            sourceKey,
            firstSnapshot,
            error,
            stackTrace,
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _listenerFailed(
          generation,
          sourceKey,
          firstSnapshot,
          error,
          stackTrace,
        );
      },
    );
    return firstSnapshot.future;
  }

  Future<void> _watchDocument(
    int generation,
    String sourceKey,
    String collection,
    DocumentReference<Map<String, dynamic>> document, {
    bool optional = false,
  }) {
    if (!_isCurrent(generation)) return Future<void>.value();
    final ready = _subscriptionReady[sourceKey];
    if (ready != null) return ready.future;

    final firstSnapshot = Completer<void>();
    _subscriptionReady[sourceKey] = firstSnapshot;
    _subscriptions[sourceKey] = document.snapshots().listen(
      (snapshot) {
        if (!_isCurrent(generation)) return;
        try {
          final data = snapshot.data();
          _replaceQuerySource(
            generation,
            sourceKey,
            collection,
            data == null ? {} : {snapshot.id: data},
          );
          if (!firstSnapshot.isCompleted) firstSnapshot.complete();
        } catch (error, stackTrace) {
          _listenerFailed(
            generation,
            sourceKey,
            firstSnapshot,
            error,
            stackTrace,
            optional: optional,
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _listenerFailed(
          generation,
          sourceKey,
          firstSnapshot,
          error,
          stackTrace,
          optional: optional,
        );
      },
    );
    return firstSnapshot.future;
  }

  void _listenerFailed(
    int generation,
    String sourceKey,
    Completer<void> firstSnapshot,
    Object error,
    StackTrace stackTrace, {
    bool optional = false,
  }) {
    if (!_isCurrent(generation)) return;
    if (firstSnapshot.isCompleted) {
      if (optional) {
        debugPrint(
          'CARPS: optional Firestore listener $sourceKey failed: $error',
        );
        unawaited(_stopListener(sourceKey));
      } else {
        final message = error is FirebaseException
            ? error.message ?? error.code
            : error.toString();
        _recordPersistenceError('Firestore sync failed ($sourceKey): $message');
        unawaited(_stopListener(sourceKey));
      }
      return;
    }
    if (optional) {
      debugPrint(
        'CARPS: optional Firestore listener $sourceKey failed: $error',
      );
      firstSnapshot.complete();
      unawaited(_stopListener(sourceKey));
      return;
    }
    final message = error is FirebaseException
        ? error.message ?? error.code
        : error.toString();
    firstSnapshot.completeError(
      StateError('Firestore sync failed ($sourceKey): $message'),
      stackTrace,
    );
    unawaited(_stopListener(sourceKey));
  }

  void _replaceQuerySource(
    int generation,
    String sourceKey,
    String collection,
    Map<String, Map<String, dynamic>> documents,
  ) {
    if (!_isCurrent(generation)) return;
    _querySources[sourceKey] = _QuerySource(collection, documents);
    _rebuildCollection(collection);
    if (collection == 'registrationNotes') {
      _rebuildCollection('registrations');
    }
    if (collection == 'registrations') {
      for (final eventId in _teamRegistrationEvents) {
        _stats[eventId] = _recount(eventId);
      }
    }
    notifyListeners();
    final changesScope =
        collection == 'events' ||
        (sourceKey.startsWith('base:') &&
            const {
              'eventAccess',
              'invitations',
              'registrations',
              'attendance',
              'profiles',
            }.contains(collection));
    if (changesScope) {
      final userId = _activeUserId;
      if (userId != null) _scheduleScopeSync(generation, userId);
    }
  }

  void _rebuildCollection(String collection) {
    final documents = <String, Map<String, dynamic>>{};
    for (final source in _querySources.values) {
      if (source.collection == collection) {
        documents.addAll(source.documents);
      }
    }
    switch (collection) {
      case 'profiles':
        _users.clear();
        for (final data in documents.values) {
          final user = _codec.decodeUser(
            data,
            email: data['id'] == _activeUserId ? _activeEmail : '',
          );
          _users[user.id] = user;
        }
        return;
      case 'events':
        _events
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final event = _codec.decodeEvent(data);
              return MapEntry(event.id, event);
            }),
          );
        return;
      case 'invitations':
        _invitations
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final invitation = _codec.decodeInvitation(data);
              return MapEntry(invitation.id, invitation);
            }),
          );
        return;
      case 'registrations':
        _registrations
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              var registration = _codec.decodeRegistration(data);
              final note = _registrationNotes[registration.id];
              if (note != null) {
                registration = registration.copyWith(note: note);
              }
              return MapEntry(registration.id, registration);
            }),
          );
        return;
      case 'registrationNotes':
        _registrationNotes.clear();
        for (final data in documents.values) {
          final id = data['registrationId'];
          final note = data['note'];
          if (id is String && note is String) _registrationNotes[id] = note;
        }
        break;
      case 'passes':
        _passes
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final pass = _codec.decodePass(data);
              return MapEntry(pass.id, pass);
            }),
          );
        return;
      case 'attendance':
        _attendance
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final record = _codec.decodeAttendance(data);
              return MapEntry(
                _attendanceId(record.eventId, record.userId),
                record,
              );
            }),
          );
        return;
      case 'posts':
        _posts
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final post = _codec.decodePost(data);
              return MapEntry(post.id, post);
            }),
          );
        return;
      case 'reviews':
        _reviews
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final review = _codec.decodeReview(data);
              return MapEntry(review.id, review);
            }),
          );
        return;
      case 'notifications':
        _notifications
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final notification = _codec.decodeNotification(data);
              return MapEntry(notification.id, notification);
            }),
          );
        return;
      case 'cases':
        _cases
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final supportCase = _codec.decodeCase(data);
              return MapEntry(supportCase.id, supportCase);
            }),
          );
        return;
      case 'eventStats':
        _stats
          ..clear()
          ..addEntries(
            documents.values.map((data) {
              final stats = _codec.decodeEventStats(data);
              return MapEntry(stats.eventId, stats);
            }),
          );
        return;
    }
    if (collection == 'registrationNotes') {
      for (final registration in _registrations.values.toList()) {
        final note = _registrationNotes[registration.id];
        if (note != null) {
          _registrations[registration.id] = registration.copyWith(note: note);
        }
      }
    }
  }

  Future<void> _stopListener(String sourceKey) async {
    final subscription = _subscriptions.remove(sourceKey);
    final ready = _subscriptionReady.remove(sourceKey);
    if (ready != null && !ready.isCompleted) ready.complete();
    await subscription?.cancel();
    final source = _querySources.remove(sourceKey);
    if (source != null) {
      _rebuildCollection(source.collection);
      if (source.collection == 'registrationNotes') {
        _rebuildCollection('registrations');
      }
      notifyListeners();
    }
  }

  Future<void> _stopListenersExcept(String prefix, Set<String> keep) async {
    final obsolete = _subscriptions.keys
        .where((key) => key.startsWith(prefix) && !keep.contains(key))
        .toList();
    await Future.wait(obsolete.map(_stopListener));
  }

  Future<void> _stopAllListeners() async {
    final subscriptions = _subscriptions.values.toList();
    _subscriptions.clear();
    for (final ready in _subscriptionReady.values) {
      if (!ready.isCompleted) ready.complete();
    }
    _subscriptionReady.clear();
    _querySources.clear();
    await Future.wait(
      subscriptions.map((subscription) => subscription.cancel()),
    );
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

  Future<void> _load(
    int generation,
    String sourceKey,
    String collection,
    Query<Map<String, dynamic>> query,
  ) => _watchQuery(generation, sourceKey, collection, query);

  @override
  void clear() {
    _loadGeneration++;
    _currentLoad = null;
    _initialLoadInProgress = false;
    _scopeSyncRequested = false;
    _activeUserId = null;
    _activeEmail = '';
    unawaited(_stopAllListeners());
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
    _registrationNotes.clear();
    _teamRegistrationEvents.clear();
    _pendingEventCreations.clear();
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
  void Function()? _statsUpdateFor(Registration? previous, Registration value) {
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
    }, operation: 'profile ${value.id}');
  }

  @override
  List<CarpsEvent> get events => List.unmodifiable(_events.values);
  @override
  CarpsEvent? event(String id) => _events[id];
  @override
  void saveEvent(CarpsEvent value) {
    final isCreation = !_events.containsKey(value.id);
    _events[value.id] = value;
    if (isCreation) _pendingEventCreations.add(value.id);
    notifyListeners();
    final generation = _loadGeneration;
    final userId = _activeUserId;
    _enqueue(
      () async {
        await _firestore
            .collection('events')
            .doc(value.id)
            .set(_codec.encodeEvent(value));
      },
      operation: 'events/${value.id}',
      onSuccess: () {
        if (generation != _loadGeneration) return;
        if (!_pendingEventCreations.remove(value.id)) return;
        if (userId != null && userId == _activeUserId) {
          _scheduleScopeSync(generation, userId);
        }
      },
    );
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
    }, operation: 'invitation ${value.id}');
  }

  @override
  void saveCoHostAcceptance(Invitation invitation, CarpsEvent event) {
    _invitations[invitation.id] = invitation;
    _events[event.id] = event;
    notifyListeners();
    _enqueue(() async {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('invitations').doc(invitation.id),
        _codec.encodeInvitation(invitation),
      );
      batch.set(
        _firestore
            .collection('eventAccess')
            .doc(_eventAccessId(event.id, invitation.inviteeId)),
        {
          'eventId': event.id,
          'userId': invitation.inviteeId,
          'invitationId': invitation.id,
        },
        SetOptions(merge: true),
      );
      batch.set(
        _firestore.collection('events').doc(event.id),
        _codec.encodeEvent(event),
      );
      await batch.commit();
    }, operation: 'co-host acceptance ${invitation.id}');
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
    _enqueue(
      () async {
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
      },
      operation: 'registration ${value.id}',
      onSuccess: publishStats,
    );
  }

  @override
  void saveApprovedRegistration(Registration registration, GuestPass pass) {
    final previous = _registrations[registration.id];
    _registrations[registration.id] = registration;
    _passes[pass.id] = pass;
    final publishStats = _statsUpdateFor(previous, registration);
    notifyListeners();
    _enqueue(
      () async {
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
      },
      operation: 'registration ${registration.id}',
      onSuccess: publishStats,
    );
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
    }, operation: 'attendance correction ${supportCase.id}');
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
    }, operation: 'post deletion $id');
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
    }, operation: '$collection/$id');
  }

  /// Queues [write] after earlier writes. A success never clears an earlier
  /// failure: the error stays until the person dismisses it
  /// ([clearPersistenceError]), a [load] succeeds, or [clear] runs.
  /// [onSuccess] runs only once [write] reached the server.
  void _enqueue(
    Future<void> Function() write, {
    required String operation,
    void Function()? onSuccess,
  }) {
    final userId = _activeUserId;
    _writeTail = _writeTail.then((_) async {
      try {
        await write();
      } on FirebaseException catch (error) {
        _recordWriteFailure(
          userId,
          '$operation: ${error.message ?? error.code}',
        );
        return;
      } catch (error) {
        // Keep the queue alive whatever went wrong.
        _recordWriteFailure(userId, '$operation: $error');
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
    _recordPersistenceError('Firestore write failed: $message');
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

  @override
  void dispose() {
    _loadGeneration++;
    unawaited(_stopAllListeners());
    super.dispose();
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

class _QuerySource {
  const _QuerySource(this.collection, this.documents);

  final String collection;
  final Map<String, Map<String, dynamic>> documents;
}
