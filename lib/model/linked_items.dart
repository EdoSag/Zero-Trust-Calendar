import 'package:flutter/foundation.dart';
import 'package:zt_suite_items/zt_suite_items.dart';

/// What Calendar needs of a ZT Notes note. Read from the encrypted Notes
/// items (Notes' `Note.toItemJson`); tolerant of fields newer versions add.
@immutable
class LinkedNote {
  const LinkedNote({
    required this.id,
    required this.title,
    required this.body,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String body;
  final DateTime updatedAt;

  String get displayTitle {
    if (title.trim().isNotEmpty) return title.trim();
    final firstLine = body.trim().split('\n').first.trim();
    return firstLine.isEmpty ? 'Untitled note' : firstLine;
  }

  /// A note not in the trash, or null for notebooks, tags and trashed
  /// notes. Read by zt_suite_items' [SuiteNote].
  static LinkedNote? fromItem(
    String id,
    Map<String, Object?>? json,
    DateTime updatedAt,
  ) {
    final note = SuiteNote.fromItem(id, json, updatedAt);
    if (note == null || note.trashed) return null;
    return LinkedNote(
      id: id,
      title: note.title,
      body: note.body,
      updatedAt: updatedAt,
    );
  }
}

/// A ZT Tasks task with a due date, shown on the calendar.
@immutable
class LinkedTask {
  const LinkedTask({
    required this.id,
    required this.title,
    required this.due,
    required this.completed,
    required this.hasTime,
    this.repeats = false,
  });

  final String id;
  final String title;
  final DateTime due;
  final bool completed;

  /// False when the due date is just a day (stored at midnight).
  final bool hasTime;

  /// A repeating task: ZT Tasks rolls it on to the next date when it's
  /// ticked off, so Calendar leaves that to ZT Tasks.
  final bool repeats;

  /// A live task with a due date, or null. Read by zt_suite_items'
  /// [SuiteTask]; new tasks Calendar makes use [SuiteTask.newJson].
  static LinkedTask? fromItem(String id, Map<String, Object?>? json) {
    final task = SuiteTask.fromItem(id, json);
    final due = task?.due;
    if (task == null || !task.isLive || due == null) return null;
    return LinkedTask(
      id: id,
      title: task.displayTitle('Untitled task'),
      due: due,
      completed: task.completed,
      hasTime: task.hasTime,
      repeats: task.repeats,
    );
  }
}

/// A ZT Contacts contact: a guest to pick, and their birthdays.
@immutable
class LinkedContact {
  const LinkedContact({
    required this.id,
    required this.name,
    this.emails = const [],
    this.phones = const [],
    this.birthdays = const [],
  });

  final String id;
  final String name;
  final List<String> emails;
  final List<String> phones;

  /// (month, day, year or null).
  final List<(int, int, int?)> birthdays;

  /// A live contact, or null. Read by zt_suite_items' [SuiteContact].
  static LinkedContact? fromItem(String id, Map<String, Object?>? json) {
    final contact = SuiteContact.fromItem(id, json);
    if (contact == null) return null;
    return LinkedContact(
      id: id,
      name: contact.name,
      emails: contact.emails,
      phones: contact.phones,
      birthdays: contact.birthdays,
    );
  }
}
