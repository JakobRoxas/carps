import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/carps_icons.dart';

import '../../controllers/app_controller.dart';
import '../../core/format.dart';
import '../../core/theme/carps_colors.dart';
import '../../core/widgets/carps_widgets.dart';
import '../../models/carps_models.dart';

/// Assigned-admin moderation and report review.
/// Settings → Help → report → assigned admin → targeted action or no action
/// → recorded outcome → reporter notified without private details.
class AdminView extends StatelessWidget {
  const AdminView({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final me = app.me!;
    if (!me.isAdmin) {
      return const CarpsPage(
        title: 'Admin',
        children: [
          EmptyState(
            title: 'Admin permission required',
            message: 'Admin is an assigned permission, never something you choose at sign-up.',
          ),
        ],
      );
    }
    final cases = app.support.casesFor(me.id);
    final open = cases.where((c) => c.status == CaseStatus.open).toList();
    final closed = cases.where((c) => c.status == CaseStatus.closed).toList();
    final events = app.data.events.where((event) => !event.isRemoved).toList();
    final posts = app.data.posts;
    return CarpsPage(
      title: 'Admin moderation',
      children: [
        Text(
          'Admins can review and remove inappropriate content. Removing an event hides it but preserves its participation history. Admins don\'t decide event admission; that stays with builders.',
          style: TextStyle(color: context.carps.textSecondary),
        ),
        const SizedBox(height: 20),
        Text(
          'Events (${events.length})',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        if (events.isEmpty)
          const EmptyState(
            title: 'No events to review',
            message: 'There are no active event listings.',
          ),
        for (final event in events)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SurfaceCard(
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () => context.push('/event/${event.id}'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            event.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            '${event.isPrivate ? 'Private' : 'Public'} · ${shortDate(event.start)}',
                          ),
                        ],
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _confirmModeration(
                      context,
                      title: 'Remove this event?',
                      message: 'The event will be hidden from members. Registration, attendance, posts, and reviews will be preserved.',
                      action: () => app.events.removeEvent(me.id, event.id),
                      success: 'Event removed from member views.',
                    ),
                    child: const Text('Remove event'),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          'Posts and comments (${posts.length})',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        if (posts.isEmpty)
          const EmptyState(
            title: 'No posts to review',
            message: 'There are no posts or comments to review.',
          ),
        for (final post in posts)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SurfaceCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () => context.push('/post/${post.id}'),
                          child: Text(
                            '${app.data.userById(post.authorId)?.displayName ?? 'Member'}: ${post.body}',
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _confirmModeration(
                          context,
                          title: 'Delete this post?',
                          message: 'This permanently deletes the post and its comments.',
                          action: () => app.feed.deletePost(me.id, post.id),
                          success: 'Post deleted.',
                        ),
                        child: const Text('Delete post'),
                      ),
                    ],
                  ),
                  for (final comment in post.comments)
                    Padding(
                      padding: const EdgeInsets.only(left: 12, top: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${app.data.userById(comment.authorId)?.displayName ?? 'Member'}: ${comment.body}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          TextButton(
                            onPressed: () => _confirmModeration(
                              context,
                              title: 'Delete this comment?',
                              message: 'The comment and any direct replies will be removed.',
                              action: () => app.feed.deleteComment(
                                me.id,
                                post.id,
                                comment.id,
                              ),
                              success: 'Comment deleted.',
                            ),
                            child: const Text('Delete comment'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          'Open (${open.length})',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        if (open.isEmpty)
          const EmptyState(
            title: 'No open reports',
            message: 'You\'re all caught up.',
          ),
        for (final c in open) _CaseCard(supportCase: c),
        const SizedBox(height: 24),
        Text(
          'Closed (${closed.length})',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        for (final c in closed) _CaseCard(supportCase: c),
      ],
    );
  }
}

Future<void> _confirmModeration(
  BuildContext context, {
  required String title,
  required String message,
  required VoidCallback action,
  required String success,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Confirm'),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true) return;
  runAction(context, action, success: success);
}

class _CaseCard extends StatefulWidget {
  const _CaseCard({required this.supportCase});
  final SupportCase supportCase;
  @override
  State<_CaseCard> createState() => _CaseCardState();
}

class _CaseCardState extends State<_CaseCard> {
  CaseOutcome _outcome = CaseOutcome.noAction;
  bool _hostConfirmed = false;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final svc = app.support;
    final c = context.carps;
    final sc = widget.supportCase;
    final reporter = app.data.userById(sc.reporterId);
    final link = svc.parseLink(sc.link);
    final event = link.eventId == null
        ? null
        : app.data.eventById(link.eventId!);
    final post = link.postId == null ? null : app.data.postById(link.postId!);
    final reg = event == null
        ? null
        : svc.registrationFor(event.id, sc.reporterId);
    final att = event == null
        ? null
        : svc.attendanceFor(event.id, sc.reporterId);
    final closed = sc.status == CaseStatus.closed;

    String outcomeLabel(CaseOutcome o) => switch (o) {
      CaseOutcome.noAction => 'Close without changes',
      CaseOutcome.warnedUser => 'Warn the user involved',
      CaseOutcome.removedPost => 'Remove the linked post',
      CaseOutcome.attendanceCorrected => 'Correct attendance (host confirmed)',
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SurfaceCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    sc.category,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                StatusChip(
                  closed ? StatusKind.ended : StatusKind.pending,
                  label: closed ? 'Closed' : 'Open',
                ),
              ],
            ),
            Text(
              'From ${reporter?.displayName} · ${relative(sc.createdAt, svc.now)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Text(sc.details),
            if (sc.link != null) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(CarpsIcons.link, size: 14, color: c.textSecondary),
                  const SizedBox(width: 4),
                  Text(sc.link!, style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.muted,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const CaptionLabel('Linked record (minimum needed)'),
                  const SizedBox(height: 6),
                  if (event == null && post == null)
                    const Text('No CARPS record linked.'),
                  if (event != null) ...[
                    Text(
                      '${event.title} · ${shortDate(event.start)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      'Host: ${app.data.userById(event.hostId)?.displayName} · ${event.isPrivate ? 'Private' : 'Public'}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Reporter\'s registration: ${reg?.status.name ?? 'none'} · attendance: ${att == null ? 'not recorded' : 'recorded ${timeOfDay(att.arrivedAt)}'}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    Text(
                      'A request or approval is not proof of presence. Confirm with the host before correcting.',
                      style: TextStyle(fontSize: 11, color: c.textSecondary),
                    ),
                  ],
                  if (post != null)
                    Text(
                      'Post by ${app.data.userById(post.authorId)?.displayName}: “${post.body}”',
                    ),
                  if (link.postId != null && post == null)
                    const Text('Linked post no longer exists.'),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (closed) ...[
              Text(
                'Outcome: ${outcomeLabel(sc.outcome!)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                'Decision note: ${sc.decisionNote}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(
                'Closed ${relative(sc.closedAt!, svc.now)} · reporter notified',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ] else ...[
              const CaptionLabel('Decision'),
              RadioGroup<CaseOutcome>(
                groupValue: _outcome,
                onChanged: (v) => setState(() => _outcome = v!),
                child: Column(
                  children: [
                    for (final o in CaseOutcome.values)
                      RadioListTile<CaseOutcome>(
                        contentPadding: EdgeInsets.zero,
                        value: o,
                        enabled: switch (o) {
                          CaseOutcome.removedPost => post != null,
                          CaseOutcome.attendanceCorrected =>
                            event != null &&
                                reg?.status == RegistrationStatus.approved &&
                                att == null,
                          _ => true,
                        },
                        title: Text(outcomeLabel(o)),
                      ),
                  ],
                ),
              ),
              if (_outcome == CaseOutcome.attendanceCorrected)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _hostConfirmed,
                  onChanged: (v) => setState(() => _hostConfirmed = v ?? false),
                  title: Text(
                    'I confirmed the arrival with the host (${event == null ? '' : app.data.userById(event.hostId)?.displayName})',
                  ),
                ),
              TextField(
                controller: _note,
                maxLines: 2,
                decoration: const InputDecoration(
                  hintText: 'Record why you made this decision (required)',
                ),
              ),
              const SizedBox(height: 10),
              CarpsButton(
                label: 'Record decision & notify reporter',
                onPressed: () => runAction(
                  context,
                  () => svc.resolveCase(
                    adminId: app.me!.id,
                    caseId: sc.id,
                    outcome: _outcome,
                    note: _note.text,
                    hostConfirmed: _hostConfirmed,
                  ),
                  success: 'Decision recorded. Reporter notified without private details.',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
