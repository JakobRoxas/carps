part of 'carps_domain_operations.dart';

mixin EventManagementOperations
    on CarpsServiceBase, EventQueryOperations, NotificationOperations {
  void _requireHostingTeam(String actorId, CarpsEvent event) {
    if (event.isRemoved) {
      throw const RuleViolation('This event was removed by an admin.');
    }
    if (!event.isHostingTeam(actorId)) {
      throw const RuleViolation('Only the hosting team can do that.');
    }
  }

  String? validateEventDraft({
    required String title,
    required String venue,
    required DateTime start,
    required DateTime end,
    bool isNew = true,
  }) {
    if (title.trim().length < 4) {
      return 'Give the event a title (4+ characters).';
    }
    if (venue.trim().isEmpty) return 'Add a venue so guests know where to go.';
    if (!end.isAfter(start)) return 'End time must be after the start time.';
    if (isNew && start.isBefore(now)) {
      return 'Start time must be in the future.';
    }
    return null;
  }

  CarpsEvent createEvent({
    required String actorId,
    required String title,
    required String description,
    required String topic,
    required String venue,
    required String area,
    required DateTime start,
    required DateTime end,
    required EventVisibility visibility,
    String? coverAsset,
    int? capacity,
    bool featuredOnProfile = false,
    Iterable<String> coHostInviteeIds = const [],
    Iterable<String> guestInviteeIds = const [],
  }) {
    final actor = requireUser(actorId);
    if (!actor.hostingEnabled) {
      throw const RuleViolation('Enable hosting tools to publish events.');
    }
    final error = validateEventDraft(
      title: title,
      venue: venue,
      start: start,
      end: end,
    );
    if (error != null) throw RuleViolation(error);
    // Validate every invitation before anything is written (no partial save).
    final inviteProblem = invitationProblem(
      actorId: actorId,
      hostId: actorId,
      coHostInviteeIds: coHostInviteeIds,
      guestInviteeIds: guestInviteeIds,
    );
    if (inviteProblem != null) throw RuleViolation(inviteProblem);
    final event = CarpsEvent(
      id: repo.nextId('ev'),
      hostId: actorId,
      title: title.trim(),
      description: description.trim(),
      topic: topic,
      venue: venue.trim(),
      area: area,
      start: start,
      end: end,
      visibility: visibility,
      coverAsset: coverAsset,
      capacity: capacity,
      featuredOnProfile: featuredOnProfile,
    );
    repo.saveEvent(event);
    _sendInvitations(
      actorId,
      event,
      coHostInviteeIds: coHostInviteeIds,
      guestInviteeIds: guestInviteeIds,
    );
    return repo.event(event.id) ?? event;
  }

  /// Why the given batch of co-host / guest invitations cannot be sent, or
  /// null. Already-invited people are fine: they are skipped, not re-invited.
  String? invitationProblem({
    required String actorId,
    required String hostId,
    CarpsEvent? event,
    Iterable<String> coHostInviteeIds = const [],
    Iterable<String> guestInviteeIds = const [],
  }) {
    if (event?.isRemoved ?? false) {
      return 'Removed events can no longer be managed.';
    }
    bool onTeam(String id) =>
        id == hostId || (event?.isHostingTeam(id) ?? false);
    final newCoHosts = coHostInviteeIds.where(
      (id) =>
          !onTeam(id) &&
          (event == null || coHostInvitation(event.id, id) == null),
    );
    if (newCoHosts.isNotEmpty && actorId != hostId) {
      return 'Only the builder can invite co-hosts.';
    }
    for (final id in newCoHosts) {
      final invitee = repo.user(id);
      if (invitee == null) return 'Account not found.';
      if (!invitee.hostingEnabled) {
        return 'Co-hosts need hosting tools enabled.';
      }
    }
    for (final id in guestInviteeIds) {
      if (repo.user(id) == null) return 'Account not found.';
      if (onTeam(id)) return 'Hosts do not need a guest invitation.';
    }
    return null;
  }

  /// Sends only the invitations that do not exist yet. Call after
  /// [invitationProblem] returned null.
  void _sendInvitations(
    String actorId,
    CarpsEvent event, {
    Iterable<String> coHostInviteeIds = const [],
    Iterable<String> guestInviteeIds = const [],
  }) {
    for (final id in coHostInviteeIds.toSet()) {
      if (event.isHostingTeam(id) || coHostInvitation(event.id, id) != null) {
        continue;
      }
      inviteCoHost(actorId, event.id, id);
    }
    for (final id in guestInviteeIds.toSet()) {
      if (guestInvitation(event.id, id) != null) continue;
      inviteGuest(actorId, event.id, id);
    }
  }

  CarpsEvent updateEvent({
    required String actorId,
    required String eventId,
    required String title,
    required String description,
    required String topic,
    required String venue,
    required String area,
    required DateTime start,
    required DateTime end,
    required EventVisibility visibility,
    String? coverAsset,
    int? capacity,
    required bool featuredOnProfile,
    Iterable<String> coHostInviteeIds = const [],
    Iterable<String> guestInviteeIds = const [],
  }) {
    final event = requireEvent(eventId);
    _requireHostingTeam(actorId, event);
    final blocker = editBlocker(event);
    if (blocker != null) throw RuleViolation(blocker);
    final started = !now.isBefore(event.start);
    if (started && visibility != event.visibility) {
      // Flipping visibility after start would expose (or hide) social content
      // that attendees shared under the original audience.
      throw const RuleViolation(
        "Visibility can't change once the event has started.",
      );
    }
    if (started && start != event.start) {
      throw const RuleViolation(
        "The start time can't change once the event has started.",
      );
    }
    final error = validateEventDraft(
      title: title,
      venue: venue,
      start: start,
      end: end,
      isNew: false,
    );
    if (error != null) throw RuleViolation(error);
    // Featuring is a builder-only choice; a co-host's form cannot change it.
    final featured = actorId == event.hostId
        ? featuredOnProfile
        : event.featuredOnProfile;
    // Validate every invitation before anything is written (no partial save).
    final inviteProblem = invitationProblem(
      actorId: actorId,
      hostId: event.hostId,
      event: event,
      coHostInviteeIds: coHostInviteeIds,
      guestInviteeIds: guestInviteeIds,
    );
    if (inviteProblem != null) throw RuleViolation(inviteProblem);
    final venueChanged = venue.trim() != event.venue;
    final updated = event.copyWith(
      title: title.trim(),
      description: description.trim(),
      topic: topic,
      venue: venue.trim(),
      area: area,
      start: start,
      end: end,
      visibility: visibility,
      coverAsset: coverAsset,
      capacity: capacity,
      featuredOnProfile: featured,
    );
    repo.saveEvent(updated);
    if (venueChanged) {
      // A venue change is an event-management notice, never a social post.
      postNotice(
        actorId,
        eventId,
        'Venue changed to ${venue.trim()}.',
        isVenueChange: true,
      );
    }
    _sendInvitations(
      actorId,
      repo.event(eventId)!,
      coHostInviteeIds: coHostInviteeIds,
      guestInviteeIds: guestInviteeIds,
    );
    return repo.event(eventId)!;
  }

  /// Why the listing can no longer be edited, or null.
  String? editBlocker(CarpsEvent event) {
    if (event.isRemoved) return 'This event was removed by an admin.';
    if (event.isCancelled) return "Cancelled events can't be edited.";
    if (event.isEnded(now)) {
      return "This event has ended. Past listings can't be edited.";
    }
    return null;
  }

  /// Whether the visibility control is still editable (only before start).
  bool canChangeVisibility(CarpsEvent event) =>
      editBlocker(event) == null && now.isBefore(event.start);

  void setFeatured(String actorId, String eventId, bool featured) {
    final event = requireEvent(eventId);
    if (event.isRemoved) {
      throw const RuleViolation('This event was removed by an admin.');
    }
    if (event.hostId != actorId) {
      throw const RuleViolation('Only the builder can feature this listing.');
    }
    repo.saveEvent(event.copyWith(featuredOnProfile: featured));
  }

  void cancelEvent(String actorId, String eventId) {
    final event = requireEvent(eventId);
    _requireHostingTeam(actorId, event);
    if (event.isRemoved) {
      throw const RuleViolation('This event was removed by an admin.');
    }
    if (event.isEnded(now)) {
      throw const RuleViolation('This event has already ended.');
    }
    repo.saveEvent(event.copyWith(status: EventStatus.cancelled));
    for (final r in registrationsForEvent(eventId).where((r) => r.isActive)) {
      _notify(
        r.userId,
        NotificationKind.cancelled,
        '${event.title} was cancelled',
        'The listing stays available so your link still works.',
        eventId: eventId,
      );
    }
  }

  void removeEvent(String adminId, String eventId) {
    if (!(repo.user(adminId)?.isAdmin ?? false)) {
      throw const RuleViolation('Admin permission required.');
    }
    final event = requireEvent(eventId);
    if (event.isRemoved) {
      throw const RuleViolation('This event was already removed.');
    }
    repo.saveEvent(event.copyWith(status: EventStatus.removed));
  }

  /// Event notice / venue change. Updates the listing; creates NO post.
  void postNotice(
    String actorId,
    String eventId,
    String text, {
    bool isVenueChange = false,
  }) {
    final event = requireEvent(eventId);
    _requireHostingTeam(actorId, event);
    if (text.trim().isEmpty) {
      throw const RuleViolation('Write the notice first.');
    }
    final notice = EventNotice(
      id: repo.nextId('notice'),
      text: text.trim(),
      createdAt: now,
      isVenueChange: isVenueChange,
    );
    repo.saveEvent(event.copyWith(notices: [notice, ...event.notices]));
    for (final r in registrationsForEvent(eventId).where((r) => r.isActive)) {
      _notify(
        r.userId,
        NotificationKind.notice,
        'Update: ${event.title}',
        text.trim(),
        eventId: eventId,
      );
    }
  }

  /// Pre-event shoutout to APPROVED guests. Email is simulated only.
  int sendReminder(
    String actorId,
    String eventId,
    String text, {
    bool alsoEmail = false,
  }) {
    final event = requireEvent(eventId);
    _requireHostingTeam(actorId, event);
    if (text.trim().isEmpty) {
      throw const RuleViolation('Write the reminder first.');
    }
    final approved = registrationsForEvent(eventId)
        .where((r) => r.status == RegistrationStatus.approved)
        .toList();
    for (final r in approved) {
      _notify(
        r.userId,
        NotificationKind.reminder,
        'Reminder: ${event.title}',
        text.trim(),
        eventId: eventId,
        emailSimulated: alsoEmail,
      );
    }
    return approved.length;
  }

  /// Co-host invitation. Only builders can co-host; tools unlock on accept.
  void inviteCoHost(String actorId, String eventId, String inviteeId) {
    final event = requireEvent(eventId);
    if (event.isRemoved) {
      throw const RuleViolation('This event was removed by an admin.');
    }
    if (event.hostId != actorId) {
      throw const RuleViolation('Only the builder can invite co-hosts.');
    }
    final invitee = requireUser(inviteeId);
    if (!invitee.hostingEnabled) {
      throw const RuleViolation('Co-hosts need hosting tools enabled.');
    }
    if (event.isHostingTeam(inviteeId) ||
        coHostInvitation(eventId, inviteeId) != null) {
      throw const RuleViolation('Already invited as co-host.');
    }
    repo.saveInvitation(
      Invitation(
        id: repo.nextId('inv'),
        eventId: eventId,
        inviteeId: inviteeId,
        invitedById: actorId,
        kind: InvitationKind.coHost,
        createdAt: now,
      ),
    );
    _notify(
      inviteeId,
      NotificationKind.coHostInvite,
      '${requireUser(actorId).displayName} invited you to co-host',
      '${event.title}. You get hosting tools only after you accept.',
      eventId: eventId,
    );
  }

  void respondToCoHost(String userId, String invitationId, bool accept) {
    final inv = repo.invitations.firstWhere(
      (i) => i.id == invitationId,
      orElse: () => throw const RuleViolation('Invitation not found.'),
    );
    if (inv.inviteeId != userId || inv.kind != InvitationKind.coHost) {
      throw const RuleViolation('This invitation is not yours.');
    }
    final event = requireEvent(inv.eventId);
    if (event.isRemoved) {
      throw const RuleViolation('This event was removed by an admin.');
    }
    if (inv.status == InvitationStatus.accepted) {
      if (!event.coHostIds.contains(userId)) {
        repo.saveCoHostAcceptance(
          inv,
          event.copyWith(coHostIds: [...event.coHostIds, userId]),
        );
      }
      return;
    }
    if (inv.status != InvitationStatus.sent) return;

    if (accept) {
      repo.saveCoHostAcceptance(
        inv.copyWith(status: InvitationStatus.accepted),
        event.copyWith(coHostIds: [...event.coHostIds, userId]),
      );
      _notify(
        inv.invitedById,
        NotificationKind.coHostAccepted,
        '${requireUser(userId).displayName} is now co-hosting',
        event.title,
        eventId: event.id,
      );
    } else {
      repo.saveInvitation(inv.copyWith(status: InvitationStatus.declined));
    }
  }

  /// Private guest invitation. Grants the right to REQUEST to join only.
  /// Inviting another builder as a guest never grants hosting privileges.
  void inviteGuest(String actorId, String eventId, String inviteeId) {
    final event = requireEvent(eventId);
    _requireHostingTeam(actorId, event);
    if (event.isHostingTeam(inviteeId)) {
      throw const RuleViolation('Hosts do not need a guest invitation.');
    }
    if (guestInvitation(eventId, inviteeId) != null) {
      throw const RuleViolation('Already invited.');
    }
    repo.saveInvitation(
      Invitation(
        id: repo.nextId('inv'),
        eventId: eventId,
        inviteeId: inviteeId,
        invitedById: actorId,
        kind: InvitationKind.guest,
        createdAt: now,
      ),
    );
    _notify(
      inviteeId,
      NotificationKind.guestInvite,
      '${requireUser(actorId).displayName} invited you to '
          '${event.isPrivate ? 'a private event' : 'an event'}',
      '${event.title}. You can request to join; the host still decides.',
      eventId: eventId,
    );
  }

  HostAnalytics analyticsFor(String actorId, String eventId) {
    final event = requireEvent(eventId);
    _requireHostingTeam(actorId, event);
    final regs = registrationsForEvent(eventId);
    // Withdrawal is only possible before start, so every still-approved
    // registration was a confirmed RSVP at start.
    final confirmed = regs.where(
      (r) => r.status == RegistrationStatus.approved,
    );
    final confirmedIds = confirmed.map((r) => r.userId).toSet();
    // Participating hosts are not counted unless registered.
    final arrivals = attendanceForEvent(eventId)
        .where((a) => confirmedIds.contains(a.userId))
        .length;
    final posts = repo.posts.where((p) => p.eventId == eventId).toList();
    final reviews = repo.reviews.where((r) => r.eventId == eventId).toList();
    final breakdown = List<int>.filled(5, 0);
    for (final r in reviews) {
      breakdown[r.rating - 1]++;
    }
    return HostAnalytics(
      confirmedAtStart: confirmed.length,
      arrivals: arrivals,
      postCount: posts.length,
      commentCount: posts.fold(0, (s, p) => s + p.comments.length),
      reviewCount: reviews.length,
      ratingBreakdown: breakdown,
      pendingCount: regs
          .where((r) => r.status == RegistrationStatus.pending)
          .length,
    );
  }
}
