import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';
import 'package:zt_recurrence/zt_recurrence.dart';

import '../model/calendar_event.dart';

import '../util/time_zones.dart';

/// One calendar read from an .ics file (Google Calendar's export, Apple,
/// Outlook, Proton): its name and events. Changed occurrences of a series
/// (`RECURRENCE-ID`) come back as exception events with [seriesId] set to
/// their series' id.
class IcsCalendar {
  IcsCalendar({
    required this.name,
    required this.events,
    this.method,
    this.cancelled = const [],
    this.changedOccurrences = const {},
  });
  final String? name;
  final List<CalendarEvent> events;

  /// Events the file marks `STATUS:CANCELLED` (left out of [events]): the
  /// UID, and for one cancelled occurrence its original start.
  final List<({String uid, DateTime? occurrence})> cancelled;

  /// Events in [events] that are one changed occurrence of a series the
  /// file doesn't contain (an organizer's update to a single date), by
  /// event id: the series UID and the occurrence's original start.
  final Map<String, ({String uid, DateTime occurrence})> changedOccurrences;

  /// `REQUEST` for an invitation, `CANCEL` for a cancellation, `PUBLISH`
  /// or null for a plain calendar file.
  final String? method;
}

abstract final class Ics {
  /// Reads every VEVENT of [text] (with zt_recurrence's [IcsFile]). Events
  /// without a start are skipped.
  static IcsCalendar parse(String text, {String calendarId = CalendarEvent.defaultCalendarId}) {
    final file = IcsFile.parse(text);
    final events = <CalendarEvent>[];
    // Series by UID, to attach RECURRENCE-ID exceptions afterwards.
    final seriesByUid = <String, int>{};
    final pendingExceptions = <(String, DateTime, CalendarEvent)>[];
    for (final source in file.events) {
      final event = _event(source, calendarId);
      if (event == null) continue;
      final recurrenceId = source.recurrenceId;
      if (recurrenceId != null && event.icalUid != null) {
        pendingExceptions.add((
          event.icalUid!,
          recurrenceId.toLocal(file.zones),
          event,
        ));
        continue;
      }
      if (event.icalUid != null && event.repeats) {
        seriesByUid[event.icalUid!] = events.length;
      }
      events.add(event);
    }

    final cancelled = <({String uid, DateTime? occurrence})>[
      for (final e in events)
        if (e.extra['_status'] == 'CANCELLED' && e.icalUid != null)
          (uid: e.icalUid!, occurrence: null),
    ];
    final changed = <String, ({String uid, DateTime occurrence})>{};
    for (final (uid, original, ex) in pendingExceptions) {
      final isCancelled = ex.extra['_status'] == 'CANCELLED';
      if (isCancelled) cancelled.add((uid: uid, occurrence: original));
      final i = seriesByUid[uid];
      if (i == null) {
        // A lone changed occurrence: keep it as an event, and say which
        // occurrence it replaces so an invitation update can apply it.
        if (!isCancelled) changed[ex.id] = (uid: uid, occurrence: original);
        events.add(ex);
        continue;
      }
      final series = events[i];
      events[i] = series.copyWith(exceptions: {...series.exceptions, original});
      if (!isCancelled) {
        events.add(ex.copyWith(seriesId: series.id, originalStart: original));
      }
    }
    return IcsCalendar(
      name: file.name,
      method: file.method,
      cancelled: cancelled,
      changedOccurrences: changed,
      events: [
        for (final e in events)
          if (e.extra['_status'] != 'CANCELLED') _withoutStatus(e),
      ],
    );
  }

  static CalendarEvent _withoutStatus(CalendarEvent e) {
    if (!e.extra.containsKey('_status')) return e;
    return CalendarEvent.fromJson(
      e.id,
      {...e.toJson()}..remove('_status'),
      e.updatedAt,
    )!;
  }

  static CalendarEvent? _event(IcsEvent e, String calendarId) {
    final start = e.localStart;
    final end = e.localEnd;
    if (start == null || end == null) return null;
    final allDay = e.allDay;
    final rule = e.rule;
    // The event keeps its zone: a repeating one stays on that zone's clock
    // across DST, and the details show its own time when travelling.
    final zone = allDay ? null : e.start?.zone;
    final description = e.description;
    final location = e.location;
    final conference =
        e.conference ??
        findMeetingLink(location) ??
        findMeetingLink(description);
    return CalendarEvent(
      id: const Uuid().v4(),
      title: e.summary,
      start: start,
      end: end,
      allDay: allDay,
      calendarId: calendarId,
      description: description,
      location: location,
      conferenceUrl: conference,
      guestEmails: [
        for (final a in e.attendees)
          if (a.email case final email?) email,
      ],
      rrule: rule?.toString(),
      exceptions: e.localExdates,
      reminders: e.reminders,
      icalUid: e.uid,
      timeZone: zone,
      createdAt: DateTime.now(),
      extra: e.cancelled ? {'_status': 'CANCELLED'} : const {},
    );
  }

  /// Writes [events] as an .ics file other calendars can import.
  static String write(
    Iterable<CalendarEvent> events, {
    String name = 'ZT Calendar',
    DateTime? now,
    IcsInvite? invite,
  }) {
    final stamp = _utc(now ?? DateTime.now());
    final out = StringBuffer()
      ..write('BEGIN:VCALENDAR\r\n')
      ..write('VERSION:2.0\r\n')
      ..write('PRODID:-//Zero-Trust//ZT Calendar//EN\r\n')
      ..write('CALSCALE:GREGORIAN\r\n');
    if (invite != null) out.write('METHOD:REQUEST\r\n');
    _fold(out, 'X-WR-CALNAME:${icsEscape(name)}');
    final all = events.toList();
    final byId = {for (final e in all) e.id: e};
    for (final e in all) {
      final uid = e.icalUid ?? '${e.id}@zt-calendar';
      out.write('BEGIN:VEVENT\r\n');
      if (e.seriesId != null && byId[e.seriesId] != null) {
        final series = byId[e.seriesId]!;
        _fold(out, 'UID:${series.icalUid ?? '${series.id}@zt-calendar'}');
        final orig = e.originalStart!;
        _fold(
          out,
          series.allDay
              ? 'RECURRENCE-ID;VALUE=DATE:${_date(orig)}'
              : 'RECURRENCE-ID:${_utc(orig)}',
        );
      } else {
        _fold(out, 'UID:$uid');
      }
      out.write('DTSTAMP:$stamp\r\n');
      if (e.allDay) {
        out.write('DTSTART;VALUE=DATE:${_date(e.start)}\r\n');
        out.write('DTEND;VALUE=DATE:${_date(e.end)}\r\n');
      } else if (zoneFor(e.timeZone) case final zone?) {
        out.write('DTSTART;TZID=${e.timeZone}:${_wall(zone, e.start)}\r\n');
        out.write('DTEND;TZID=${e.timeZone}:${_wall(zone, e.end)}\r\n');
      } else {
        out.write('DTSTART:${_utc(e.start)}\r\n');
        out.write('DTEND:${_utc(e.end)}\r\n');
      }
      _fold(out, 'SUMMARY:${icsEscape(e.title)}');
      if (e.location.isNotEmpty) {
        _fold(out, 'LOCATION:${icsEscape(e.location)}');
      }
      final call = e.conferenceUrl;
      // Most calendars don't read CONFERENCE yet, so the link also goes in
      // the description.
      final description = call != null && !e.description.contains(call)
          ? [if (e.description.isNotEmpty) e.description, 'Join: $call'].join('\n\n')
          : e.description;
      if (description.isNotEmpty) {
        _fold(out, 'DESCRIPTION:${icsEscape(description)}');
      }
      if (call != null) {
        _fold(out, 'CONFERENCE;VALUE=URI;FEATURE=VIDEO:$call');
      }
      if (invite != null) {
        out.write('SEQUENCE:${e.inviteSequence}\r\n');
        out.write('STATUS:CONFIRMED\r\n');
        final org = invite.organizerEmail;
        if (org != null && org.isNotEmpty) {
          _fold(
            out,
            'ORGANIZER${invite.organizerName == null ? '' : ';CN=${icsParam(invite.organizerName!)}'}:mailto:$org',
          );
        }
        for (final (guestName, email) in invite.guests) {
          _fold(
            out,
            'ATTENDEE;ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=TRUE'
            '${guestName == null ? '' : ';CN=${icsParam(guestName)}'}:mailto:$email',
          );
        }
      }
      if (e.rrule != null) _fold(out, 'RRULE:${e.rrule}');
      for (final x in (e.exceptions.toList()..sort())) {
        final zone = zoneFor(e.timeZone);
        out.write(
          e.allDay
              ? 'EXDATE;VALUE=DATE:${_date(x)}\r\n'
              : zone != null
              ? 'EXDATE;TZID=${e.timeZone}:${_wall(zone, x)}\r\n'
              : 'EXDATE:${_utc(x)}\r\n',
        );
      }
      for (final m in e.reminders) {
        out
          ..write('BEGIN:VALARM\r\n')
          ..write('ACTION:DISPLAY\r\n')
          ..write('DESCRIPTION:Reminder\r\n')
          ..write('TRIGGER:-PT${m}M\r\n')
          ..write('END:VALARM\r\n');
      }
      out.write('END:VEVENT\r\n');
    }
    out.write('END:VCALENDAR\r\n');
    return out.toString();
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}${_two(d.month)}${_two(d.day)}';

  static String _wall(tz.Location zone, DateTime t) {
    final w = wallClockIn(zone, t);
    return '${_date(w)}T${_two(w.hour)}${_two(w.minute)}${_two(w.second)}';
  }

  static String _utc(DateTime t) {
    final u = t.toUtc();
    return '${_date(u)}T${_two(u.hour)}${_two(u.minute)}${_two(u.second)}Z';
  }

  /// [line] folded at 75 octets (RFC 5545 3.1), ended with CRLF.
  static void _fold(StringBuffer out, String line) => out
    ..write(icsFold(line))
    ..write('\r\n');
}

/// Who an emailed invitation is from and to (iCalendar METHOD:REQUEST).
class IcsInvite {
  const IcsInvite({
    required this.organizerEmail,
    this.organizerName,
    required this.guests,
  });

  final String? organizerEmail;
  final String? organizerName;

  /// (name or null, email).
  final List<(String?, String)> guests;
}
