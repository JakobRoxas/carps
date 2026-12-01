import 'package:carps/models/carps_models.dart';
import 'package:carps/repositories/mock_carps_repository.dart';
import 'package:carps/services/carps_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The scanner is open from publishing until the event ends, so hosts can
/// test passes before the event. It closes when the event ends or is
/// cancelled.
void main() {
  late DateTime clock;
  late MockCarpsRepository repo;
  late CarpsService svc;
  const clinic = DemoIds.clinicNext; // Mika hosts it; starts in 2 days

  setUp(() {
    clock = DateTime(2026, 11, 24, 15);
    repo = MockCarpsRepository.seeded(clock);
    svc = CarpsService(repo, clock: () => clock);
  });

  String approvedPass() {
    final reg = svc.requestToJoin(DemoIds.ana, clinic);
    svc.decide(DemoIds.mika, reg.id, approve: true);
    return svc.passFor(clinic, DemoIds.ana)!.token;
  }

  test('scanner is open days before the event starts', () {
    final event = repo.event(clinic)!;
    expect(clock.isBefore(event.start.subtract(const Duration(days: 1))),
        isTrue);
    expect(svc.scannerOpen(event), isTrue);
  });

  test('a pass can be scanned before the start, once', () {
    final token = approvedPass();
    final first = svc.scan(DemoIds.mika, clinic, token);
    expect(first.outcome, ScanOutcome.checkedIn);
    expect(svc.hasAttended(clinic, DemoIds.ana), isTrue);

    final again = svc.scan(DemoIds.mika, clinic, token);
    expect(again.outcome, ScanOutcome.alreadyCheckedIn);
  });

  test('scanner closes when the event ends', () {
    final token = approvedPass();
    clock = repo.event(clinic)!.end;
    expect(svc.scannerOpen(repo.event(clinic)!), isFalse);
    expect(svc.scan(DemoIds.mika, clinic, token).outcome,
        ScanOutcome.outsideWindow);
    expect(svc.hasAttended(clinic, DemoIds.ana), isFalse);
  });

  test('scanner is closed for a cancelled event', () {
    final token = approvedPass();
    svc.cancelEvent(DemoIds.mika, clinic);
    expect(svc.scannerOpen(repo.event(clinic)!), isFalse);
    expect(svc.scan(DemoIds.mika, clinic, token).outcome,
        isNot(ScanOutcome.checkedIn));
  });
}
