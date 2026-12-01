import 'package:carps/models/carps_models.dart';
import 'package:carps/repositories/carps_repository.dart';
import 'package:carps/repositories/mock_carps_repository.dart';
import 'package:carps/services/carps_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// A guest's view in Firebase mode: they can read events and profiles but
/// not other people's registrations, only the name-free `eventStats` doc.
class _GuestViewRepository extends MockCarpsRepository {
  final Map<String, EventStats> stats = {};

  @override
  EventStats? eventStats(String eventId) => stats[eventId];
}

void main() {
  final now = DateTime(2026, 11, 24, 15);
  late _GuestViewRepository repo;
  late CarpsService svc;
  const event = DemoIds.techNight;

  setUp(() {
    final seeded = MockCarpsRepository.seeded(now);
    repo = _GuestViewRepository();
    for (final user in seeded.users) {
      repo.saveUser(user);
    }
    for (final e in seeded.events) {
      repo.saveEvent(e);
    }
    svc = CarpsService(repo, clock: () => now);
  });

  CarpsEvent techNight() => repo.event(event)!;

  test('spots left uses the stats count when the roster is not readable', () {
    expect(svc.goingCount(event), 0);
    repo.stats[event] = const EventStats(eventId: event, going: 7);
    expect(svc.goingCount(event), 7);
  });

  test('social proof comes from stats for guests, without names', () {
    final viewer = repo.user(DemoIds.bea)!;
    final topic = techNight().topic;
    repo.saveUser(viewer.copyWith(interests: [topic]));

    repo.stats[event] = EventStats(eventId: event, interestCounts: {topic: 2});
    expect(svc.socialProof(DemoIds.bea, techNight()), isNull);

    repo.stats[event] = EventStats(eventId: event, interestCounts: {topic: 3});
    expect(
      svc.socialProof(DemoIds.bea, techNight()),
      '3+ people who like ${topic.toLowerCase()} are going',
    );
  });

  test("the viewer's own active request is not counted as social proof", () {
    final viewer = repo.user(DemoIds.bea)!;
    final topic = techNight().topic;
    repo.saveUser(viewer.copyWith(interests: [topic]));
    repo.saveRegistration(Registration(
      id: 'reg_${event}_${DemoIds.bea}',
      eventId: event,
      userId: DemoIds.bea,
      status: RegistrationStatus.pending,
      requestedAt: now,
    ));
    // 3 matching includes Bea herself, so only 2 others.
    repo.stats[event] = EventStats(eventId: event, interestCounts: {topic: 3});
    expect(svc.socialProof(DemoIds.bea, techNight()), isNull);
  });
}
