import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_suite_items/zt_suite_items.dart';

import '../model/linked_items.dart';
import '../planner/planner_model.dart';

/// The sibling apps whose data Calendar shows: notes linked to events, tasks
/// with due dates, contacts as guests and their birthdays.
enum LinkedApp {
  notes('notes', 'dev.sagron.zerotrustnotes', writable: true),
  tasks('tasks', 'dev.sagron.zerotrusttasks', writable: true),
  contacts('contacts', 'dev.sagron.zerotrustcontacts');

  const LinkedApp(this.appId, this.androidPackage, {this.writable = false});

  /// The app's id: its HKDF label and `vault_items.app` value.
  final String appId;
  final String androidPackage;

  /// Calendar writes to Notes only to create a new note ("Meeting notes"
  /// for an event), and to Tasks only to create a task, tick one off or set
  /// its Planner fields (length, Auto-schedule). It never writes Contacts.
  final bool writable;
}

/// The other apps' keys for the unlocked account, by app id, derived from
/// the account key at unlock (see AppGate) and zeroed when the vault locks.
final linkedKeysProvider =
    NotifierProvider<ZtSiblingKeys, Map<String, Uint8List>>(
      () => ZtSiblingKeys({for (final app in LinkedApp.values) app.appId}),
    );

/// Calendar's own encrypted copy of a sibling app's items (`calendar_notes`,
/// `calendar_tasks`, `calendar_contacts`), opened with that app's key and
/// kept up to date from the account. Separate from the other app's own
/// file; deleting it loses nothing. Contacts is read only: its engine can't
/// upload.
final linkedMirrorProvider = FutureProvider.family<ZtSiblingMirror, LinkedApp>(
  (ref, app) => openSiblingMirror(
    ref,
    reader: 'calendar',
    appId: app.appId,
    key: ref.watch(linkedKeysProvider.select((m) => m[app.appId])),
    writable: app.writable,
  ),
);

/// What Calendar writes to ZT Notes and ZT Tasks, through their copies.
extension LinkedMirrorWrites on ZtSiblingMirror {
  bool get _writable =>
      LinkedApp.values.any((a) => a.appId == appId && a.writable);

  /// Creates a new item (never overwrites one) and pushes it.
  Future<String> create(Map<String, Object?> json) async {
    if (!_writable) throw StateError('Calendar never writes $appId');
    final id = const Uuid().v4();
    await engine.save(id, json);
    refresh().ignore();
    return id;
  }

  Future<Map<String, Object?>> _storedTask(String id) async {
    final item = await store.get(id);
    final json = item?.json;
    if (item == null || item.deleted || json == null) {
      throw StateError('That task is gone');
    }
    return json;
  }

  /// Ticks a ZT Tasks task off (or back on), changing only `isCompleted`,
  /// `completedAt` and `updatedAt` and keeping every other field as stored.
  Future<void> setTaskCompleted(String id, bool completed) async {
    if (appId != LinkedApp.tasks.appId) {
      throw StateError('Only tasks are ticked off');
    }
    final json = await _storedTask(id);
    await engine.save(
      id,
      SuiteTask.completedJson(json, completed, DateTime.now()),
    );
    refresh().ignore();
  }

  /// Changes a task's Planner fields (`planMinutes`, `planAuto`, ...) and
  /// `updatedAt`, keeping every other field as stored.
  Future<void> setTaskPlanFields(
    String id,
    Map<String, Object?> changes,
  ) async {
    if (appId != LinkedApp.tasks.appId) {
      throw StateError('Only tasks are planned');
    }
    final json = await _storedTask(id);
    await engine.save(id, PlannerTask.withPlanFields(json, changes, DateTime.now()));
    refresh().ignore();
  }

  /// Moves a task's due date to [day], keeping its time of day and every
  /// other field as stored.
  Future<void> setTaskDueDay(String id, DateTime day) async {
    if (appId != LinkedApp.tasks.appId) {
      throw StateError('Only tasks have due dates');
    }
    final json = await _storedTask(id);
    await engine.save(id, PlannerTask.withDueDay(json, day, DateTime.now()));
    refresh().ignore();
  }
}

Stream<List<LocalItem>> _items(Ref ref, LinkedApp app) async* {
  final mirror = await ref.watch(linkedMirrorProvider(app).future);
  yield* mirror.watch();
}

/// ZT Notes notes (not trashed), newest first. Empty until the first pull.
final linkedNotesProvider = StreamProvider<List<LinkedNote>>((ref) async* {
  await for (final items in _items(ref, LinkedApp.notes)) {
    yield [
      for (final i in items)
        ?LinkedNote.fromItem(i.itemId, i.json, i.updatedAt),
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  }
});

/// ZT Tasks tasks that have a due date.
final linkedTasksProvider = StreamProvider<List<LinkedTask>>((ref) async* {
  await for (final items in _items(ref, LinkedApp.tasks)) {
    yield [for (final i in items) ?LinkedTask.fromItem(i.itemId, i.json)];
  }
});

/// ZT Tasks tasks as the Planner reads them, with or without a due date.
@immutable
class PlannerTaskList {
  const PlannerTaskList(this.tasks, {required this.refreshOk});
  final List<PlannerTask> tasks;

  /// [ZtSiblingMirror.lastRefreshOk] when the list was read.
  final bool? refreshOk;

  /// Whether the list can be planned from: the first pull has finished, and
  /// if it failed (offline) there are tasks from an earlier one.
  bool get ready => refreshOk == true || (refreshOk == false && tasks.isNotEmpty);
}

final plannerTasksProvider = StreamProvider<PlannerTaskList>((ref) async* {
  final mirror = await ref.watch(linkedMirrorProvider(LinkedApp.tasks).future);
  await for (final items in mirror.watch()) {
    yield PlannerTaskList(
      [for (final i in items) ?PlannerTask.fromItem(i.itemId, i.json)],
      refreshOk: mirror.lastRefreshOk,
    );
  }
});

/// Sets a task's Planner fields in ZT Tasks
/// ([LinkedMirrorWrites.setTaskPlanFields]). Tests replace it.
final plannerTaskWriterProvider =
    Provider<Future<void> Function(String id, Map<String, Object?> changes)>(
      (ref) => (id, changes) async {
        final mirror = await ref.read(linkedMirrorProvider(LinkedApp.tasks).future);
        await mirror.setTaskPlanFields(id, changes);
      },
    );

/// ZT Contacts contacts, by name.
final linkedContactsProvider = StreamProvider<List<LinkedContact>>((
  ref,
) async* {
  await for (final items in _items(ref, LinkedApp.contacts)) {
    yield [for (final i in items) ?LinkedContact.fromItem(i.itemId, i.json)]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
});

/// Ticks a task off in ZT Tasks, or back on
/// ([LinkedMirrorWrites.setTaskCompleted]). Tests replace it.
final plannerTaskCompleterProvider =
    Provider<Future<void> Function(String id, bool completed)>(
      (ref) => (id, completed) async {
        final mirror = await ref.read(linkedMirrorProvider(LinkedApp.tasks).future);
        await mirror.setTaskCompleted(id, completed);
      },
    );

/// Moves a task's due date in ZT Tasks ([LinkedMirrorWrites.setTaskDueDay]).
/// Tests replace it.
final plannerTaskDueWriterProvider =
    Provider<Future<void> Function(String id, DateTime day)>(
      (ref) => (id, day) async {
        final mirror = await ref.read(linkedMirrorProvider(LinkedApp.tasks).future);
        await mirror.setTaskDueDay(id, day);
      },
    );
