import 'package:carps/models/carps_models.dart';
import 'package:carps/repositories/mock_carps_repository.dart';
import 'package:carps/services/carps_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Rule tests for the CARPS 2.0 bug fixes: edit locks, approval window,
/// host self check-in and tagging, builder-only edits, wrong-event scans and
/// profile counts.
void main() {
  late DateTime clock;
  late MockCarpsRepository repo;
  late CarpsService svc;

  setUp(() {
    clock = DateTime(2026, 11, 24, 15);
    repo = MockCarpsRepository.seeded(clock);
    svc = CarpsService(repo, clock: () => clock);
  });

  const live = DemoIds.pickleballLive;

  /// Saves [eventId] as-is except for the given overrides.
  CarpsEvent edit(
    String actorId,
    String eventId, {
    String? title,
    EventVisibility? visibility,
    bool? featured,
    DateTime? start,
    List<String> coHosts = const [],
    List<String> guests = const [],
  }) {
    final e = repo.event(eventId)!;
    return svc.updateEvent(
      actorId: actorId,
      eventId: eventId,
      title: title ?? e.title,
      description: e.description,
      topic: e.topic,
      venue: e.venue,
      area: e.area,
      start: start ?? e.start,
      end: e.end,
      visibility: visibility ?? e.visibility,
      coverAsset: e.coverAsset,
      capacity: e.capacity,
      featuredOnProfile: featured ?? e.featuredOnProfile,
      coHostInviteeIds: coHosts,
      guestInviteeIds: guests,
    );
  }

  void startLive([Duration after = const Duration(minutes: 10)]) =>
      clock = repo.event(live)!.start.add(after);

  void acceptCoHost(String eventId, String userId) {
    svc.inviteCoHost(repo.event(eventId)!.hostId, eventId, userId);
    svc.respondToCoHost(userId, svc.coHostInvitation(eventId, userId)!.id, true);
  }

  group('Bug 1 · edits after start / end', () {
    test('ended and cancelled events cannot be edited', () {
      expect(
        () => edit(DemoIds.mika, DemoIds.clinicPast,
            visibility: EventVisibility.public),
        throwsA(isA<RuleViolation>()),
      );
      expect(repo.event(DemoIds.clinicPast)!.isPrivate, isTrue);
      expect(() => edit(DemoIds.mika, DemoIds.pickleballPast, title: 'Renamed'),
          throwsA(isA<RuleViolation>()));
      expect(
          () => edit(DemoIds.david, DemoIds.chessCancelled, title: 'Renamed'),
          throwsA(isA<RuleViolation>()));
      expect(svc.editBlocker(repo.event(DemoIds.clinicPast)!), isNotNull);
    });

    test('visibility is locked once the event starts', () {
      expect(svc.canChangeVisibility(repo.event(live)!), isTrue);
      startLive();
      expect(svc.canChangeVisibility(repo.event(live)!), isFalse);
      expect(
        () => edit(DemoIds.mika, live, visibility: EventVisibility.private),
        throwsA(isA<RuleViolation>()),
      );
      expect(repo.event(live)!.isPrivate, isFalse);
      // Moving the start back into the future cannot reopen the lock.
      expect(
        () => edit(DemoIds.mika, live,
            start: clock.add(const Duration(minutes: 30))),
        throwsA(isA<RuleViolation>()),
      );
      // Other details can still change during the event.
      expect(edit(DemoIds.mika, live, title: 'Open Play (Court 2)').title,
          'Open Play (Court 2)');
    });

    test('visibility can change before start', () {
      final e = edit(DemoIds.mika, live, visibility: EventVisibility.private);
      expect(e.isPrivate, isTrue);
    });
  });

  group('Bug 2 · approvals close at start', () {
    test('approve throws after start; decline still allowed', () {
      final marco = svc.registrationFor(live, DemoIds.marco)!;
      expect(svc.canApprove(repo.event(live)!), isTrue);
      startLive(Duration.zero);
      expect(svc.canApprove(repo.event(live)!), isFalse);
      expect(() => svc.decide(DemoIds.mika, marco.id, approve: true),
          throwsA(isA<RuleViolation>()));
      expect(svc.passFor(live, DemoIds.marco), isNull);
      svc.decide(DemoIds.mika, marco.id, approve: false);
      expect(svc.registrationFor(live, DemoIds.marco)!.status,
          RegistrationStatus.declined);
    });

    test('approve after the event ended also throws', () {
      final marco = svc.registrationFor(live, DemoIds.marco)!;
      svc.endEventNow(live);
      expect(() => svc.decide(DemoIds.mika, marco.id, approve: true),
          throwsA(isA<RuleViolation>()));
    });
  });

  group('Bug 3 · host presence and tags', () {
    test('hosting team can mark themselves present only during the event', () {
      expect(() => svc.markSelfPresent(DemoIds.mika, live),
          throwsA(isA<RuleViolation>()),
          reason: 'not before start');
      expect(() => svc.markSelfPresent(DemoIds.ana, live),
          throwsA(isA<RuleViolation>()),
          reason: 'not on the hosting team');
      startLive();
      final a = svc.markSelfPresent(DemoIds.mika, live);
      expect(a.scannedById, DemoIds.mika);
      expect(a.passId, isNull);
      svc.markSelfPresent(DemoIds.mika, live); // idempotent
      expect(
          svc.attendanceForEvent(live).where((x) => x.userId == DemoIds.mika),
          hasLength(1));
      svc.endEventNow(live);
      expect(svc.canPostAbout(DemoIds.mika, repo.event(live)!), isTrue);
      expect(svc.historyFor(DemoIds.mika).map((h) => h.event.id),
          contains(live));
    });

    test('marking present after the event ended is rejected', () {
      svc.endEventNow(live);
      expect(() => svc.markSelfPresent(DemoIds.mika, live),
          throwsA(isA<RuleViolation>()));
    });

    test('host self check-in is not counted in turnout', () {
      final sofia = svc.passFor(live, DemoIds.sofia)!.token;
      startLive();
      svc.scan(DemoIds.mika, live, sofia);
      svc.markSelfPresent(DemoIds.mika, live);
      final a = svc.analyticsFor(DemoIds.mika, live);
      expect(a.arrivals, 1);
      expect(a.confirmedAtStart, 2); // Sofia + Paolo
      expect(a.turnout, 0.5);
    });

    test('co-hosts are taggable only after their presence is recorded', () {
      acceptCoHost(live, DemoIds.david);
      final sofia = svc.passFor(live, DemoIds.sofia)!.token;
      startLive();
      svc.scan(DemoIds.mika, live, sofia);
      svc.endEventNow(live);

      final ids = svc.tagCandidates(live, DemoIds.sofia).map((u) => u.id);
      expect(ids, contains(DemoIds.mika), reason: 'builder is always taggable');
      expect(ids, isNot(contains(DemoIds.david)));
      expect(ids, isNot(contains(DemoIds.sofia)));
      expect(
          () => svc.publishPost(
              authorId: DemoIds.sofia,
              eventId: live,
              body: 'Fun night',
              taggedIds: [DemoIds.david]),
          throwsA(isA<RuleViolation>()));
      svc.publishPost(
          authorId: DemoIds.sofia,
          eventId: live,
          body: 'Fun night',
          taggedIds: [DemoIds.mika]);
    });

    test('a co-host who marked themselves present can be tagged', () {
      acceptCoHost(live, DemoIds.david);
      final sofia = svc.passFor(live, DemoIds.sofia)!.token;
      startLive();
      svc.scan(DemoIds.mika, live, sofia);
      svc.markSelfPresent(DemoIds.david, live);
      svc.endEventNow(live);
      expect(svc.tagCandidates(live, DemoIds.sofia).map((u) => u.id),
          contains(DemoIds.david));
      final post = svc.publishPost(
          authorId: DemoIds.sofia,
          eventId: live,
          body: 'Thanks hosts',
          taggedIds: [DemoIds.mika, DemoIds.david]);
      expect(post.taggedIds, containsAll([DemoIds.mika, DemoIds.david]));
    });
  });

  group('Bug 4 · builder-only edits and invitations', () {
    test('a co-host cannot change featured', () {
      acceptCoHost(live, DemoIds.david);
      final before = repo.event(live)!.featuredOnProfile;
      edit(DemoIds.david, live, featured: !before, title: 'Co-host edit');
      final after = repo.event(live)!;
      expect(after.featuredOnProfile, before);
      expect(after.title, 'Co-host edit');
      // The builder still can.
      edit(DemoIds.mika, live, featured: !before);
      expect(repo.event(live)!.featuredOnProfile, !before);
    });

    test('a co-host inviting co-hosts fails before anything is saved', () {
      acceptCoHost(live, DemoIds.david);
      final title = repo.event(live)!.title;
      expect(
          () => edit(DemoIds.david, live,
              title: 'Should not save', coHosts: [DemoIds.mika, DemoIds.sam]),
          throwsA(isA<RuleViolation>()));
      expect(repo.event(live)!.title, title);
    });

    test('invalid co-host invitee is rejected before saving', () {
      final title = repo.event(live)!.title;
      expect(
          () => edit(DemoIds.mika, live,
              title: 'Should not save', coHosts: [DemoIds.ana]),
          throwsA(isA<RuleViolation>()),
          reason: 'Ana has no hosting tools');
      expect(repo.event(live)!.title, title);
    });

    test('already-invited people are skipped, not errors', () {
      svc.inviteCoHost(DemoIds.mika, DemoIds.clinicNext, DemoIds.david);
      final before = repo.invitations.length;
      edit(
        DemoIds.mika,
        DemoIds.clinicNext,
        title: 'Clinic #2 (moved)',
        coHosts: [DemoIds.david],
        guests: [DemoIds.ana, DemoIds.bea],
      );
      expect(repo.event(DemoIds.clinicNext)!.title, 'Clinic #2 (moved)');
      expect(repo.invitations.length, before + 1, reason: 'only Bea is new');
      expect(svc.guestInvitation(DemoIds.clinicNext, DemoIds.bea), isNotNull);
      // Retrying the same save keeps working.
      edit(DemoIds.mika, DemoIds.clinicNext,
          coHosts: [DemoIds.david], guests: [DemoIds.ana, DemoIds.bea]);
      expect(repo.invitations.length, before + 1);
    });

    test('a co-host can still invite guests', () {
      acceptCoHost(live, DemoIds.david);
      edit(DemoIds.david, live, guests: [DemoIds.bea]);
      expect(svc.guestInvitation(live, DemoIds.bea), isNotNull);
      expect(() => edit(DemoIds.david, live, guests: [DemoIds.mika]),
          throwsA(isA<RuleViolation>()),
          reason: 'the hosting team needs no guest invitation');
    });

    test('createEvent validates invitations before publishing', () {
      final count = repo.events.length;
      expect(
        () => svc.createEvent(
          actorId: DemoIds.mika,
          title: 'Bad invite',
          description: '',
          topic: 'Pickleball',
          venue: 'Court 1',
          area: 'Makati',
          start: clock.add(const Duration(days: 1)),
          end: clock.add(const Duration(days: 1, hours: 2)),
          visibility: EventVisibility.public,
          coHostInviteeIds: [DemoIds.ana],
        ),
        throwsA(isA<RuleViolation>()),
      );
      expect(repo.events.length, count);
    });
  });

  group('Bug 5 · wrong-event scans', () {
    test('another private event is only named if the scanner can view it', () {
      // David's private event; Ana is approved for it.
      final other = svc.createEvent(
        actorId: DemoIds.david,
        title: 'Secret Supper Club',
        description: '',
        topic: 'Food',
        venue: 'Somewhere',
        area: 'Makati',
        start: clock.add(const Duration(days: 2)),
        end: clock.add(const Duration(days: 2, hours: 2)),
        visibility: EventVisibility.private,
        guestInviteeIds: [DemoIds.ana],
      );
      final reg = svc.requestToJoin(DemoIds.ana, other.id);
      svc.decide(DemoIds.david, reg.id, approve: true);
      final token = svc.passFor(other.id, DemoIds.ana)!.token;

      final r = svc.scan(DemoIds.mika, live, token);
      expect(r.outcome, ScanOutcome.wrongEvent);
      expect(r.event, isNull);

      // Mika's own private clinic can be named to Mika.
      final clinicReg = svc.requestToJoin(DemoIds.ana, DemoIds.clinicNext);
      svc.decide(DemoIds.mika, clinicReg.id, approve: true);
      final clinic = svc.scan(DemoIds.mika, live,
          svc.passFor(DemoIds.clinicNext, DemoIds.ana)!.token);
      expect(clinic.outcome, ScanOutcome.wrongEvent);
      expect(clinic.event?.id, DemoIds.clinicNext);
    });
  });

  group('Bug 6 · profile counts', () {
    int publicAttended(String userId) => repo.attendance
        .where((a) =>
            a.userId == userId && !(repo.event(a.eventId)?.isPrivate ?? true))
        .length;

    test('attended count hides private sessions from outsiders', () {
      final all = svc.attendedCount(DemoIds.ana);
      expect(all, greaterThan(publicAttended(DemoIds.ana)));
      expect(svc.attendedCountFor(DemoIds.ana, DemoIds.ana), all);
      expect(svc.attendedCountFor(DemoIds.bea, DemoIds.ana),
          publicAttended(DemoIds.ana));
      expect(svc.attendedCountFor(null, DemoIds.ana),
          publicAttended(DemoIds.ana));
      // Paolo was invited to the private clinic but never checked in.
      expect(svc.attendedCountFor(DemoIds.paolo, DemoIds.ana),
          publicAttended(DemoIds.ana));
      // A verified attendee of the clinic may count it.
      expect(svc.attendedCountFor(DemoIds.sofia, DemoIds.ana), all);
    });

    test('hosted count hides private listings from outsiders', () {
      final all = svc.hostedCount(DemoIds.mika);
      final public = repo.events
          .where((e) =>
              e.isHostingTeam(DemoIds.mika) && !e.isCancelled && !e.isPrivate)
          .length;
      expect(all, greaterThan(public));
      expect(svc.hostedCountFor(DemoIds.mika, DemoIds.mika), all);
      expect(svc.hostedCountFor(null, DemoIds.mika), public);
      expect(svc.hostedCountFor(DemoIds.bea, DemoIds.mika), public);
      // Ana is invited to / registered for both private clinics.
      expect(svc.hostedCountFor(DemoIds.ana, DemoIds.mika), all);
    });
  });
}
