import 'dart:async';
import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:zt_reminders/zt_reminders.dart';

import '../model/calendar_event.dart';
import '../planner/planner_answers.dart';
import '../planner/planner_model.dart';
import 'package:zerotrust_calendar/l10n/l10n.dart';

/// One reminder the OS should show at [at], for one occurrence of an event.
@immutable
class ScheduledReminder {
  const ScheduledReminder({
    required this.eventId,
    required this.occurrence,
    required this.at,
    required this.title,
    required this.body,
    this.hasPlace = false,
    this.hasNote = false,
    this.hasGuests = false,
    this.planEnd = false,
  });

  final String eventId;
  final DateTime occurrence;
  final DateTime at;

  /// The event's title, or "Event" when titles are off in settings. The
  /// only event text that leaves the vault: the OS has to hold it to show
  /// the reminder while Calendar is locked.
  final String title;

  /// "14:00 to 15:00", "Tomorrow, all day".
  final String body;

  /// Which buttons the reminder gets besides Snooze: "Map", "Note",
  /// "Running late". Only whether the event has a place, a linked note or
  /// guests reaches the OS, never what they are.
  final bool hasPlace;
  final bool hasNote;
  final bool hasGuests;

  /// The question a Planner block asks when it ends ("Finished ...?"),
  /// with its own buttons, instead of a reminder before an event.
  final bool planEnd;

  List<String> get actions => planEnd ? ReminderAction.planEndActions : [
    ReminderAction.snooze,
    if (hasPlace) ReminderAction.map,
    if (hasNote) ReminderAction.note,
    if (hasGuests) ReminderAction.late,
  ];

  int get notificationId =>
      idFor('$eventId|${occurrence.toUtc().toIso8601String()}|'
          '${at.toUtc().toIso8601String()}');

  /// FNV-1a, so the id is the same on every run (String.hashCode isn't).
  static int idFor(String key) => ztReminderId(key);

  /// Carried on the notification so a tap can open the event, and Snooze
  /// can show it again. The title and body are already in the
  /// notification itself.
  String get payload => jsonEncode({
    'e': eventId,
    'o': occurrence.toUtc().toIso8601String(),
    't': title,
    'b': body,
    'a': actions.join(','),
  });

  static (String, DateTime?)? parsePayload(String? payload) {
    final p = ReminderPayload.parse(payload);
    return p == null ? null : (p.eventId, p.occurrence);
  }

  @override
  bool operator ==(Object other) =>
      other is ScheduledReminder &&
      other.notificationId == notificationId &&
      other.title == title &&
      other.body == body &&
      other.payload == payload;

  @override
  int get hashCode => Object.hash(notificationId, title, body, payload);
}

/// Buttons on a reminder.
abstract final class ReminderAction {
  static const snooze = 'snooze';
  static const map = 'map';
  static const note = 'note';
  static const late = 'late';

  /// On the question a Planner block asks when it ends.
  static const planDone = 'plan-done';
  static const planMore = 'plan-more';
  static const planSkip = 'plan-skip';
  static const planEndActions = [planDone, planMore, planSkip];

  static Map<String, String> get labels => {
    snooze: currentL10n.snooze10Min,
    map: currentL10n.map,
    note: currentL10n.note,
    late: currentL10n.runningLate,
    planDone: currentL10n.plannerDone,
    planMore: currentL10n.plannerNeedMoreTime,
    planSkip: currentL10n.plannerDidNotDoIt,
  };

  /// Buttons that do their work without opening the app, so they work
  /// while Calendar is locked: Snooze, and a block's answers (kept on the
  /// phone until the next unlock). The others need the unlocked app, since
  /// the place, note and guests stay in the vault.
  static bool inBackground(String action) =>
      action == snooze || planEndActions.contains(action);

  /// The Planner answer a button stands for, or null for other buttons.
  static PlanAnswerKind? planAnswer(String? action) => switch (action) {
    planDone => PlanAnswerKind.done,
    planMore => PlanAnswerKind.more,
    planSkip => PlanAnswerKind.skip,
    _ => null,
  };

  static const snoozeFor = Duration(minutes: 10);
}

/// A reminder's payload, read back from a tap or a button.
@immutable
class ReminderPayload {
  const ReminderPayload({
    required this.eventId,
    this.occurrence,
    this.title = 'Event',
    this.body = '',
    this.actions = const [],
    this.snoozed = false,
  });

  final String eventId;
  final DateTime? occurrence;
  final String title;
  final String body;
  final List<String> actions;

  /// A reminder snoozed from its notification; kept by [ReminderScheduler.sync].
  final bool snoozed;

  String encode() => jsonEncode({
    'e': eventId,
    if (occurrence != null) 'o': occurrence!.toUtc().toIso8601String(),
    't': title,
    'b': body,
    'a': actions.join(','),
    if (snoozed) 's': 1,
  });

  /// Also reads the older `eventId|occurrence` payloads.
  static ReminderPayload? parse(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    if (payload.startsWith('{')) {
      try {
        final m = jsonDecode(payload) as Map<String, Object?>;
        final id = m['e'];
        if (id is! String) return null;
        return ReminderPayload(
          eventId: id,
          occurrence: DateTime.tryParse((m['o'] as String?) ?? '')?.toLocal(),
          title: (m['t'] as String?) ?? currentL10n.event,
          body: (m['b'] as String?) ?? '',
          actions: [
            for (final a in ((m['a'] as String?) ?? '').split(','))
              if (a.isNotEmpty) a,
          ],
          snoozed: m['s'] == 1,
        );
      } on Object {
        return null;
      }
    }
    final parts = payload.split('|');
    return ReminderPayload(
      eventId: parts.first,
      occurrence: parts.length > 1 ? DateTime.tryParse(parts[1])?.toLocal() : null,
    );
  }
}

/// A tap on a reminder ([action] null) or on one of its buttons.
typedef ReminderTap = ({String eventId, DateTime? occurrence, String? action});

/// All-day events remind relative to this time on their first day.
const allDayReminderHour = 9;

/// The reminders [events] want between [now] and [now] + [horizon], soonest
/// first and at most [max] (Android keeps at most 500 alarms per app).
List<ScheduledReminder> remindersFor(
  Iterable<CalendarEvent> events, {
  required DateTime now,
  required String Function(CalendarEvent event, DateTime start) bodyFor,
  bool showTitles = true,
  Set<String> hiddenCalendars = const {},
  Duration horizon = const Duration(days: 30),
  int max = 150,
  bool askAtBlockEnd = false,
  String Function(CalendarEvent block)? blockEndTitle,
  String Function(CalendarEvent block)? blockEndBody,
}) {
  final out = <ScheduledReminder>[];
  final until = now.add(horizon);
  for (final e in events) {
    if (hiddenCalendars.contains(e.calendarId)) continue;
    // A task's Planner block that isn't done asks "Finished?" when it
    // ends. Habits aren't asked about: one that passes counts as kept.
    // Nor is a block being timed: the person says when they stop, and
    // its planned end is only where the timer started plus its length.
    final mark = PlanMark.of(e);
    if (askAtBlockEnd &&
        !e.allDay &&
        e.end.isAfter(now) &&
        e.end.isBefore(until) &&
        mark != null &&
        !mark.done &&
        !mark.isHabit &&
        !mark.runningAt(now)) {
      out.add(
        ScheduledReminder(
          eventId: e.id,
          occurrence: e.start,
          at: e.end,
          title: blockEndTitle?.call(e) ?? currentL10n.plannerFinishedBlock,
          body: blockEndBody?.call(e) ?? '',
          planEnd: true,
        ),
      );
    }
    // A habit skipped for the day doesn't remind (its reminders stay on
    // the block, so "keep it after all" brings them back).
    if (mark != null && mark.skipped) continue;
    if (e.reminders.isEmpty) continue;
    final longest = e.reminders.reduce((a, b) => a > b ? a : b);
    // Occurrences whose earliest reminder could fall in [now, until).
    // (All-day reminders fire up to 9 hours after their start.)
    final from = now.subtract(const Duration(days: 1));
    final to = until.add(Duration(minutes: longest + 24 * 60));
    final starts = e.occurrenceStarts(from, to);
    for (final s in starts) {
      final base = e.allDay
          ? DateTime(s.year, s.month, s.day, allDayReminderHour)
          : s;
      for (final minutes in e.reminders.toSet()) {
        final at = base.subtract(Duration(minutes: minutes));
        if (at.isAfter(now) && at.isBefore(until)) {
          final title = e.title.trim();
          out.add(
            ScheduledReminder(
              eventId: e.id,
              occurrence: s,
              at: at,
              title: showTitles && title.isNotEmpty ? title : currentL10n.event,
              body: bodyFor(e, s),
              hasPlace: e.location.trim().isNotEmpty,
              hasNote: e.noteIds.isNotEmpty,
              hasGuests: e.contactIds.isNotEmpty || e.guestEmails.isNotEmpty,
            ),
          );
        }
      }
    }
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out.length > max ? out.sublist(0, max) : out;
}

/// Hands event reminders to the OS so they fire while Calendar is closed or
/// locked.
abstract interface class ReminderScheduler {
  /// Makes the OS's pending reminders exactly [reminders].
  Future<void> sync(List<ScheduledReminder> reminders);

  /// Drops every reminder (sign-out).
  Future<void> cancelAll();

  /// Asks for notification (and exact alarm) permission. False when off.
  Future<bool> requestPermission();

  /// Reminder taps and button presses, including the one that launched
  /// the app.
  Stream<ReminderTap> get taps;

  /// Shows [notice] now, on its own channel (new bookings, K-6). A tap
  /// opens its event like a reminder does.
  Future<void> showNotice(Notice notice);
}

/// A notification shown at once rather than scheduled: someone booked a
/// slot on a booking page.
@immutable
class Notice {
  const Notice({required this.eventId, required this.title, required this.body, this.start});

  final String eventId;
  final String title;
  final String body;

  /// The booked time, so a tap opens that day.
  final DateTime? start;

  /// Same booking, same notification: shown again it replaces itself.
  int get notificationId => ScheduledReminder.idFor('notice|$eventId');

  String get payload =>
      ReminderPayload(eventId: eventId, occurrence: start, title: title, body: body).encode();
}

/// For tests and platforms without notifications.
class NoopReminderScheduler implements ReminderScheduler {
  List<ScheduledReminder> scheduled = const [];

  @override
  Future<void> sync(List<ScheduledReminder> reminders) async =>
      scheduled = reminders;

  @override
  Future<void> cancelAll() async => scheduled = const [];

  @override
  Future<bool> requestPermission() async => true;

  @override
  Stream<ReminderTap> get taps => const Stream.empty();

  final List<Notice> notices = [];

  @override
  Future<void> showNotice(Notice notice) async => notices.add(notice);
}

/// [ReminderScheduler] on Core's [ZtReminders], with the channel ids,
/// notification ids and payloads Calendar always used.
class ZtRemindersScheduler implements ReminderScheduler {
  ZtRemindersScheduler([ZtReminders? reminders])
    : _reminders =
          reminders ??
          ZtReminders.forThisPlatform(
            onBackgroundResponse: onReminderButtonInBackground,
            handleTap: handleReminderButton,
          );

  final ZtReminders _reminders;

  Future<void> initialize() => _reminders.initialize();

  @override
  Stream<ReminderTap> get taps => _reminders.taps
      .map((tap) {
        final p = ReminderPayload.parse(tap.payload);
        if (p == null) return null;
        return (
          eventId: p.eventId,
          occurrence: p.occurrence,
          action: tap.action,
        );
      })
      .where((tap) => tap != null)
      .cast<ReminderTap>();

  @override
  Future<bool> requestPermission() =>
      _reminders.requestPermission(exactAlarms: true);

  @override
  Future<void> sync(List<ScheduledReminder> reminders) => _reminders.sync(
    [
      for (final r in reminders)
        ZtReminder.at(
          id: r.notificationId,
          at: r.at,
          title: r.title,
          body: r.body,
          payload: r.payload,
          channel: reminderChannel,
          actions: reminderActions(r.actions),
          exact: true,
        ),
    ],
    // Snoozed from the notification: left to fire.
    keep: (pending) => ReminderPayload.parse(pending.payload)?.snoozed ?? false,
  );

  @override
  Future<void> cancelAll() => _reminders.cancelAll();

  @override
  Future<void> showNotice(Notice notice) => _reminders.show(
    id: notice.notificationId,
    title: notice.title,
    body: notice.body,
    payload: notice.payload,
    channel: ZtReminderChannel(
      id: 'new_bookings',
      name: currentL10n.newBookingsChannel,
      description: currentL10n.newBookingsChannelHint,
      importance: Importance.high,
      priority: Priority.high,
      category: AndroidNotificationCategory.event,
      // The lock screen shows "ZT Calendar", not who booked.
      visibility: NotificationVisibility.private,
    ),
  );
}

/// The channel event reminders come on.
ZtReminderChannel get reminderChannel => ZtReminderChannel(
  id: 'event_reminders',
  name: currentL10n.eventReminders,
  description: currentL10n.remindersBeforeYourEvents,
  importance: Importance.high,
  priority: Priority.high,
  category: AndroidNotificationCategory.event,
  // The lock screen shows "ZT Calendar", not the event's title.
  visibility: NotificationVisibility.private,
);

/// The buttons [actions] stand for.
List<ZtReminderAction> reminderActions(List<String> actions) => [
  for (final a in actions)
    ZtReminderAction(
      a,
      ReminderAction.labels[a] ?? a,
      opensApp: !ReminderAction.inBackground(a),
    ),
];

/// Snooze and a block's answers, pressed while Calendar is in front: done
/// here, so they don't open anything.
bool handleReminderButton(ZtReminderTap tap) {
  if (tap.action == ReminderAction.snooze) {
    snoozeReminder(FlutterLocalNotificationsPlugin(), tap.payload).ignore();
    return true;
  }
  if (planAnswerOf(tap.response) case final answer?) {
    recordPlanAnswer(answer).ignore();
    return true;
  }
  return false;
}

/// Shows the reminder again in [ReminderAction.snoozeFor], as the same
/// text, without opening the app (it may be locked). [payload] is the
/// reminder's own, as [ztReminderPayload] reads it.
Future<void> snoozeReminder(
  FlutterLocalNotificationsPlugin plugin,
  String? payload,
) async {
  final p = ReminderPayload.parse(payload);
  if (p == null) return;
  final again = DateTime.now().toUtc().add(ReminderAction.snoozeFor);
  final snoozed = ReminderPayload(
    eventId: p.eventId,
    occurrence: p.occurrence,
    title: p.title,
    body: p.body,
    actions: p.actions,
    snoozed: true,
  );
  await plugin.zonedSchedule(
    id: ScheduledReminder.idFor('snooze|${p.eventId}|${p.occurrence?.toUtc().toIso8601String()}'),
    title: p.title,
    body: p.body,
    payload: snoozed.encode(),
    scheduledDate: tz.TZDateTime.from(again, tz.UTC),
    notificationDetails: ZtLocalNotifications.detailsFor(
      ZtScheduledReminder(
        id: 0,
        title: p.title,
        body: p.body,
        channel: reminderChannel,
        actions: reminderActions(p.actions),
      ),
    ),
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
  );
}

/// The answer a button on a block's "Finished?" notification gave, or null
/// for any other button or tap.
PlanAnswer? planAnswerOf(NotificationResponse response) {
  final kind = ReminderAction.planAnswer(response.actionId);
  final payload = kind == null
      ? null
      : ReminderPayload.parse(ztReminderPayload(response.payload));
  return kind == null || payload == null ? null : PlanAnswer(payload.eventId, kind);
}

/// Snooze or a block's answer pressed while the app isn't in front (a
/// separate isolate, with no access to the vault).
@pragma('vm:entry-point')
void onReminderButtonInBackground(NotificationResponse response) {
  if (planAnswerOf(response) case final answer?) {
    // This isolate starts without the plugins' Dart side registered.
    DartPluginRegistrant.ensureInitialized();
    recordPlanAnswer(answer).ignore();
    return;
  }
  if (response.actionId != ReminderAction.snooze) return;
  final plugin = FlutterLocalNotificationsPlugin();
  plugin
      .initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        ),
      )
      .then((_) => snoozeReminder(plugin, ztReminderPayload(response.payload)))
      .ignore();
}

final reminderSchedulerProvider = Provider<ReminderScheduler>((ref) {
  if (kIsWeb ||
      !(defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    return NoopReminderScheduler();
  }
  return ZtRemindersScheduler();
});
