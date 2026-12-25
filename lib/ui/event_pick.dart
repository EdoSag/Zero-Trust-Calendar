import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zerotrust_calendar/l10n/l10n.dart';
import 'package:zt_keyboard_pick/zt_keyboard_pick.dart';

import '../data/subscriptions.dart';
import '../data/time_links.dart';
import '../model/calendar_event.dart';
import '../util/format.dart';

/// One occurrence of an event that ZT Keyboard can type something of.
@immutable
class PickOccurrence {
  const PickOccurrence(this.event, this.start, this.end);
  final CalendarEvent event;
  final DateTime start;
  final DateTime end;
}

/// How far ahead events are offered.
const pickDaysAhead = 30;

/// What is offered: every occurrence from today through the next
/// [pickDaysAhead] days, soonest first. With a [query], instead every event
/// whose title or place holds it, at its next occurrence (or its own time
/// when it is over), upcoming first.
List<PickOccurrence> pickOccurrences(List<CalendarEvent> events, DateTime now, String query) {
  final today = dayOf(now);
  final q = query.trim().toLowerCase();
  final out = <PickOccurrence>[];
  if (q.isEmpty) {
    final to = addDays(today, pickDaysAhead);
    for (final e in events) {
      for (final (s, end) in e.occurrencesBetween(today, to)) {
        out.add(PickOccurrence(e, s, end));
      }
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }
  for (final e in events) {
    if (!(e.title.toLowerCase().contains(q) || e.location.toLowerCase().contains(q))) continue;
    final start = e.repeats ? (e.nextStart(today) ?? e.start) : e.start;
    final end = e.allDay
        ? addDays(dayOf(start), (e.duration.inHours / 24).round())
        : start.add(e.duration);
    out.add(PickOccurrence(e, start, end));
  }
  out.sort((a, b) {
    final aPast = a.end.isBefore(now);
    final bPast = b.end.isBefore(now);
    if (aPast != bPast) return aPast ? 1 : -1;
    return aPast ? b.start.compareTo(a.start) : a.start.compareTo(b.start);
  });
  return out;
}

/// "Tuesday, November 24, 2026, 10:00 to 11:00"; only the day(s) for an
/// all-day event.
String pickWhen(BuildContext context, PickOccurrence o) {
  if (o.event.allDay) {
    final last = addDays(o.end, -1);
    return last.isAfter(o.start)
        ? context.l10n.spanTo(formatLongDay(o.start), formatLongDay(last))
        : formatLongDay(o.start);
  }
  if (sameDay(o.start, o.end) || o.end == addDays(dayOf(o.start), 1)) {
    return '${formatLongDay(o.start)}, ${formatSpan(context, o.start, o.end, false)}';
  }
  return formatSpan(context, o.start, o.end, false);
}

/// The event [o] is an occurrence of, for an asker that wants the item
/// (ZT Time links its entry back to it): the id ZT Time keeps
/// ([timeItemId]), the title ("No title" when it has none) and the
/// occurrence's times (none for an all-day event, so ZT Time offers a
/// timer).
ZtPickItem pickItemOf(BuildContext context, PickOccurrence o) {
  final title = o.event.title.trim().isEmpty ? context.l10n.noTitle : o.event.title.trim();
  return ZtPickItem(
    id: timeItemId(o.event, o.start),
    title: title,
    start: o.event.allDay ? null : o.start,
    end: o.event.allDay ? null : o.end,
  );
}

/// What can be typed of [o]: its title, when, the day, the place and the
/// video link.
List<ZtPickEntry> pickValuesOf(BuildContext context, PickOccurrence o) {
  final l10n = context.l10n;
  final e = o.event;
  return [
    if (e.title.trim().isNotEmpty) ZtPickEntry.value(e.title.trim(), label: l10n.insertEventTitle, icon: Icons.title),
    ZtPickEntry.value(pickWhen(context, o), label: l10n.insertEventWhen, icon: Icons.schedule),
    ZtPickEntry.value(formatLongDay(o.start), label: l10n.insertEventDate, icon: Icons.event),
    if (e.location.trim().isNotEmpty)
      ZtPickEntry.value(e.location.trim(), label: l10n.insertEventPlace, icon: Icons.place_outlined),
    if ((e.conferenceUrl ?? '').trim().isNotEmpty)
      ZtPickEntry.value(e.conferenceUrl!.trim(), label: l10n.insertEventLink, icon: Icons.videocam_outlined),
  ];
}

/// ZT Keyboard's "Insert from ZT apps" key, or ZT Time asking for an
/// event, opened Calendar. Called once the vault is unlocked: when this
/// screen was opened for a pick (the Android side,
/// `ZtKeyboardPick.onCreate` in MainActivity, already checked that the
/// asking app is signed with this app's own key), opens [CalendarPickPage]
/// and hands back the one text the user tapped (with the event, when ZT
/// Time asked for it), or nothing when they go back. Returns whether there
/// was a pick. [now] is for tests; the current time otherwise.
Future<bool> takeCalendarKeyboardPick(BuildContext context, {DateTime? now}) =>
    ztTakeKeyboardPick(context, (request) => CalendarPickPage(now: now, wantItem: request.wantsItem));

/// Opened by ZT Keyboard's "Insert from ZT apps" key, once the vault is
/// unlocked: the user taps a date, or an event and then what to type of it.
/// The shared pick page (`ZtPickPage`) with Calendar's own rows and words;
/// pops with that text, or with nothing when the user goes back.
class CalendarPickPage extends ConsumerWidget {
  const CalendarPickPage({super.key, this.now, this.wantItem = false});

  /// For tests; the current time otherwise.
  final DateTime? now;

  /// ZT Time asked for an event: tapping one answers at once with the
  /// event ([pickItemOf], its title as the text), instead of asking what to
  /// type.
  final bool wantItem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final now = this.now ?? DateTime.now();
    final today = dayOf(now);
    final tomorrow = addDays(today, 1);
    final events = ref.watch(allEventsProvider).value ?? const <CalendarEvent>[];
    return ZtPickPage(
      title: l10n.insertIntoKeyboard,
      searchHint: l10n.searchEvents,
      hint: l10n.insertPickHint,
      wantsItem: wantItem,
      sections: (query) => [
        // The fixed dates, only without a search; they answer with text
        // alone, also for ZT Time.
        if (query.trim().isEmpty)
          ZtPickSection(
            entries: [
              ZtPickEntry(
                leading: const Icon(Icons.today),
                title: l10n.today,
                subtitle: formatLongDay(today),
                text: formatLongDay(today),
              ),
              ZtPickEntry(
                leading: const Icon(Icons.event),
                title: l10n.tomorrow,
                subtitle: formatLongDay(tomorrow),
                text: formatLongDay(tomorrow),
              ),
              ZtPickEntry(
                leading: const Icon(Icons.calendar_month_outlined),
                title: l10n.insertAnotherDate,
                onPick: (context) async {
                  final day = await showDatePicker(
                    context: context,
                    initialDate: today,
                    firstDate: DateTime(today.year - 100),
                    lastDate: DateTime(today.year + 100),
                  );
                  return day == null ? null : ZtPickAnswer(formatLongDay(day));
                },
              ),
            ],
          ),
        ZtPickSection(
          emptyText: query.trim().isEmpty ? l10n.insertNoEvents : l10n.noEventsFound,
          entries: [
            for (final o in pickOccurrences(events, now, query))
              ZtPickEntry(
                title: o.event.title.trim().isEmpty ? l10n.noTitle : o.event.title,
                subtitle: pickWhen(context, o),
                item: pickItemOf(context, o),
                choices: pickValuesOf(context, o),
              ),
          ],
        ),
      ],
    );
  }
}
