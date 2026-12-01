import 'package:carps/models/carps_models.dart';
import 'package:carps/repositories/carps_firestore_codec.dart';
import 'package:carps/repositories/carps_repository.dart';
import 'package:carps/repositories/mock_carps_repository.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const codec = CarpsFirestoreCodec();

  Registration registration(
    String userId,
    RegistrationStatus status, {
    String eventId = 'event_1',
  }) => Registration(
    id: 'reg_${eventId}_$userId',
    eventId: eventId,
    userId: userId,
    status: status,
    requestedAt: DateTime.utc(2026, 11, 1),
  );

  UserProfile profile(String id, List<String> interests) => UserProfile(
    id: id,
    displayName: id,
    username: id,
    email: '',
    interests: interests,
  );

  test('recount counts approved as going and active registrants per interest',
      () {
    final users = {
      'a': profile('a', ['Running', 'Books']),
      'b': profile('b', ['Running', 'Running']),
      'c': profile('c', ['Running']),
      'd': profile('d', ['Running']),
    };
    final stats = EventStats.fromRegistrations('event_1', [
      registration('a', RegistrationStatus.approved),
      registration('b', RegistrationStatus.pending),
      registration('c', RegistrationStatus.withdrawn),
      registration('d', RegistrationStatus.declined),
      registration('a', RegistrationStatus.approved, eventId: 'event_2'),
    ], (id) => users[id]);

    expect(stats.going, 1);
    expect(stats.interestCount('Running'), 2);
    expect(stats.interestCount('Books'), 1);
    expect(stats.interestCount('Cooking'), 0);
  });

  test('deltas never go below zero and compare by counts only', () {
    const empty = EventStats(eventId: 'event_1');
    final joined = empty.applyDelta(
      interests: 1,
      interestNames: ['Running', 'Running'],
    );
    expect(joined.interestCount('Running'), 1);
    expect(joined.going, 0);

    final left = joined.applyDelta(
      going: -1,
      interests: -1,
      interestNames: ['Running'],
    );
    expect(left.going, 0);
    expect(left.interestCount('Running'), 0);
    expect(left.isEmpty, isTrue);
    expect(left.sameCounts(empty), isTrue);
    expect(joined.sameCounts(empty), isFalse);
  });

  test('codec round-trips stats and tolerates malformed counts', () {
    final encoded = codec.encodeEventStats(
      const EventStats(
        eventId: 'event_1',
        going: 3,
        interestCounts: {'Running': 4, 'Books': 0},
      ),
    );
    expect(encoded['eventId'], 'event_1');
    expect(encoded['going'], 3);
    expect(encoded['interestCounts'], {'Running': 4});
    expect(encoded['updatedAt'], isA<FieldValue>());

    final decoded = codec.decodeEventStats({
      'eventId': 'event_1',
      'going': -2,
      'interestCounts': {'Running': 5, 'Books': -1, 'Odd': 'x'},
      'updatedAt': Timestamp.fromDate(DateTime.utc(2026, 12, 1)),
    });
    expect(decoded.going, 0);
    expect(decoded.interestCounts, {'Running': 5});
    expect(decoded.updatedAt!.toUtc(), DateTime.utc(2026, 12, 1));
  });

  test('delta encoding omits interest counts when there is nothing to change',
      () {
    final withoutInterests = codec.encodeEventStatsDelta(
      eventId: 'event_1',
      going: -1,
      interests: 0,
      interestNames: ['Running'],
    );
    expect(withoutInterests.containsKey('interestCounts'), isFalse);
    expect(withoutInterests['going'], isA<FieldValue>());

    final withInterests = codec.encodeEventStatsDelta(
      eventId: 'event_1',
      going: 0,
      interests: 1,
      interestNames: ['Running', 'Books'],
    );
    expect(
      (withInterests['interestCounts']! as Map).keys,
      unorderedEquals(['Running', 'Books']),
    );
  });

  test('the mock repository exposes no stats so services fall back', () {
    // CarpsRepository.eventStats defaults to null.
    expect(MockCarpsRepository().eventStats('event_1'), isNull);
  });
}
