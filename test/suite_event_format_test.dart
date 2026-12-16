import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zerotrust_calendar/data/calendar_store.dart';
import 'package:zerotrust_calendar/model/calendar_event.dart';
import 'package:zt_suite_items/zt_suite_items.dart';

/// Other apps (ZT Phone, Clock, Assist, Time) read Calendar's events with
/// zt_suite_items' [SuiteEvent]. These check that the item Calendar stores
/// reads back there as Calendar means it, so a change to either side shows
/// up here.
void main() {
  /// [event] as Calendar stores it (with `kind` and `_v`), through JSON
  /// text as it is synced, and read by the shared reader.
  SuiteEvent read(CalendarEvent event) {
    final stored = eventsCollection.encode(event);
    final synced = jsonDecode(jsonEncode(stored)) as Map<String, Object?>;
    return SuiteEvent.fromItem(event.id, synced)!;
  }

  test('a timed event with its links reads the same', () {
    final event = CalendarEvent(
      id: 'e1',
      title: 'Planning',
      start: DateTime(2026, 11, 10, 9, 30),
      end: DateTime(2026, 11, 10, 10, 15),
      calendarId: 'work',
      description: 'Bring the numbers',
      location: 'Room 4',
      conferenceUrl: 'https://meet.google.com/abc-defg-hij',
      reminders: const [10, 60],
      noteIds: const ['n1'],
      contactIds: const ['c1', 'c2'],
      taskIds: const ['t1'],
      guestEmails: const ['dana@example.com'],
      outOfOffice: true,
    );
    final s = read(event);
    expect(s.id, 'e1');
    expect(s.title, 'Planning');
    expect(s.start, event.start);
    expect(s.end, event.end);
    expect(s.allDay, isFalse);
    expect(s.calendarId, 'work');
    expect(s.description, 'Bring the numbers');
    expect(s.location, 'Room 4');
    expect(s.conferenceUrl, event.conferenceUrl);
    expect(s.reminders, [10, 60]);
    expect(s.noteIds, ['n1']);
    expect(s.contactIds, ['c1', 'c2']);
    expect(s.taskIds, ['t1']);
    expect(s.guestEmails, ['dana@example.com']);
    expect(s.outOfOffice, isTrue);
    expect(s.repeats, isFalse);
  });

  test('an all-day event keeps its days', () {
    final event = CalendarEvent(
      id: 'trip',
      title: 'Trip',
      start: DateTime(2026, 12, 24),
      end: DateTime(2026, 12, 27),
      allDay: true,
    );
    final s = read(event);
    expect(s.allDay, isTrue);
    expect(s.start, DateTime(2026, 12, 24));
    expect(s.end, DateTime(2026, 12, 27));
    expect(s.calendarId, CalendarEvent.defaultCalendarId);
    expect(s.outOfOffice, isFalse);
  });

  test('a repeating series in another zone, with a moved occurrence', () {
    final series = CalendarEvent(
      id: 'standup',
      title: 'Stand-up',
      start: DateTime.utc(2026, 11, 2, 8).toLocal(),
      end: DateTime.utc(2026, 11, 2, 8, 30).toLocal(),
      rrule: 'FREQ=WEEKLY;BYDAY=MO',
      timeZone: 'Europe/Berlin',
      exceptions: {
        DateTime.utc(2026, 11, 9, 8).toLocal(),
        DateTime.utc(2026, 11, 16, 8).toLocal(),
      },
    );
    final moved = CalendarEvent(
      id: 'moved',
      title: 'Stand-up',
      start: DateTime.utc(2026, 11, 16, 9).toLocal(),
      end: DateTime.utc(2026, 11, 16, 9, 30).toLocal(),
      seriesId: 'standup',
      originalStart: DateTime.utc(2026, 11, 16, 8).toLocal(),
    );
    final s = read(series);
    expect(s.rrule, 'FREQ=WEEKLY;BYDAY=MO');
    expect(s.recurrence.toString(), series.recurrence.toString());
    expect(s.timeZone, 'Europe/Berlin');
    expect(s.exceptions, series.exceptions);
    final m = read(moved);
    expect(m.seriesId, 'standup');
    expect(m.originalStart, moved.originalStart);
    expect(m.repeats, isFalse);

    // The same occurrences as Calendar shows.
    final from = DateTime.utc(2026, 10, 26);
    final to = DateTime.utc(2026, 11, 24);
    expect([
      for (final o in SuiteEvents.between([s, m], from, to)) o.start,
    ], [...series.occurrenceStarts(from, to), moved.start]..sort());
  });

  test('an all-day series and an untitled event', () {
    final event = CalendarEvent(
      id: 'bins',
      title: '',
      start: DateTime(2026, 11, 3),
      end: DateTime(2026, 11, 4),
      allDay: true,
      rrule: 'FREQ=WEEKLY;INTERVAL=2;COUNT=4',
    );
    final s = read(event);
    expect(s.displayTitle('Untitled'), 'Untitled');
    final from = DateTime(2026, 11, 1);
    final to = DateTime(2026, 12, 31);
    expect([
      for (final o in SuiteEvents.between([s], from, to)) o.start,
    ], event.occurrenceStarts(from, to));
  });

  test('calendars and other records are not read as events', () {
    final calendar = calendarsCollection.encode(
      const ZtCalendarInfo(id: 'work', name: 'Work', color: 0xFF000000),
    );
    expect(SuiteEvent.fromItem('work', calendar), isNull);
  });
}
