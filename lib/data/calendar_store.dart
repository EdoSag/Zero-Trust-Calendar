import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart' show ZtFamilyPublisher, ztFamilyPublisherProvider;

import '../model/calendar_event.dart';
import 'event_actions.dart';
import 'family_circles.dart';
import 'shared_calendars.dart';
import 'subscriptions.dart';
import 'package:zerotrust_calendar/l10n/l10n.dart';

/// Events are items with `kind: event`, calendars `kind: calendar`.
final eventsCollection = ZtCollection<CalendarEvent>(
  kind: 'event',
  version: 1,
  fromJson: (id, json, updatedAt) =>
      CalendarEvent.fromJson(id, json, updatedAt) ??
      CalendarEvent(
        // Unreadable dates: keep it visible rather than drop it.
        id: id,
        title: (json['title'] as String?) ?? '',
        start: updatedAt.toLocal(),
        end: updatedAt.toLocal().add(const Duration(hours: 1)),
      ),
  toJson: (e) => e.toJson(),
  idOf: (e) => e.id,
);

final calendarsCollection = ZtCollection<ZtCalendarInfo>(
  kind: 'calendar',
  version: 1,
  fromJson: (id, json, _) => ZtCalendarInfo.fromJson(id, json),
  toJson: (c) => c.toJson(),
  idOf: (c) => c.id,
);

/// Every event and series in the account (including hidden calendars').
final eventsProvider = StreamProvider<List<CalendarEvent>>((ref) async* {
  final store = await ref.watch(ztLocalStoreProvider.future);
  if (store is ZtLocalStore) {
    yield* eventsCollection.watch(store);
  } else {
    yield await eventsCollection.list(store);
  }
});

/// The account's calendars, "Personal" first, shared calendars included.
/// "Personal" always exists: it has a fixed id, so two devices creating it
/// don't make two.
final calendarsProvider = StreamProvider<List<ZtCalendarInfo>>((ref) async* {
  final store = await ref.watch(ztLocalStoreProvider.future);
  final shared = ref.watch(sharedCalendarsProvider).value ?? const <SharedCalendar>[];
  final family = ref.watch(familyCirclesProvider).value ?? const <FamilyCircleCalendar>[];
  final l = appL10nFor(ref.watch(ztLanguageProvider));
  final unnamed = l.sharedCalendarUnnamed;
  List<ZtCalendarInfo> withDefault(List<ZtCalendarInfo> list) {
    final out = [
      ...mergeSharedCalendars([for (final c in list) if (!c.isFamilyCircle) c], shared, unnamed: unnamed),
      ...familyCalendarInfos(family, list, unnamed: l.familyCircleUnnamed),
    ]
      ..sort((a, b) {
        if (a.id == CalendarEvent.defaultCalendarId) return -1;
        if (b.id == CalendarEvent.defaultCalendarId) return 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    if (!out.any((c) => c.id == CalendarEvent.defaultCalendarId)) {
      out.insert(0, ZtCalendarInfo.personal);
    }
    return out;
  }

  if (store is ZtLocalStore) {
    yield* calendarsCollection.watch(store).map(withDefault);
  } else {
    yield withDefault(await calendarsCollection.list(store));
  }
});

final calendarRepositoryProvider = Provider<CalendarRepository>(
  (ref) => CalendarRepository(ref),
);

/// Saves and deletes through the shared sync controller, so every edit is
/// encrypted, stored locally and pushed to the account's other devices.
class CalendarRepository {
  CalendarRepository(this._ref);
  final Ref _ref;

  SyncController get _sync => _ref.read(ztSyncControllerProvider.notifier);
  Future<LocalItemStore> get _store => _ref.read(ztLocalStoreProvider.future);

  /// The open shared calendars' spaces, by space id.
  Map<String, SharedSpace> get _spaces => {
    for (final e in _ref.read(ztSpacesProvider).entries)
      if (e.space case final s?) e.info.id: s,
  };

  /// The family circles this phone has open, by space id.
  Map<String, SharedSpace> get _circles => {
    for (final e in _ref.read(ztFamilySpacesProvider).entries)
      if (e.space case final s?) e.info.id: s,
  };

  /// The family circle an event is kept in now, or null.
  Future<String?> _circleHolding(String eventId) async {
    for (final MapEntry(:key, :value) in _circles.entries) {
      final item = await value.store.get(familyEventItemId(eventId));
      if (item != null && !item.deleted) return key;
    }
    return null;
  }

  /// Writes to the circles go through Core's shared publisher: refused
  /// while locked, and the circles read again after each one.
  ZtFamilyPublisher get _publisher => _ref.read(ztFamilyPublisherProvider);

  Future<void> _deleteFromCircle(String spaceId, String eventId) =>
      _publisher.delete(spaceId, familyEventItemId(eventId));

  /// The space an event is stored in now, or null for the account's own
  /// store (or nowhere yet).
  Future<String?> _spaceHolding(String eventId) async {
    if (await (await _store).get(eventId) case final item? when !item.deleted) {
      return null;
    }
    for (final MapEntry(:key, :value) in _spaces.entries) {
      final item = await value.store.get(eventId);
      if (item != null && !item.deleted) return key;
    }
    return null;
  }

  Future<void> saveEvent(CalendarEvent event) async {
    if (event.readOnly) throw StateError('Subscribed events are read-only');
    var withCreated = event.createdAt == null
        ? event.copyWith(createdAt: DateTime.now())
        : event;
    final circle = familySpaceIdOf(event.calendarId);
    final inCircle = await _circleHolding(event.id);
    if (circle != null) {
      // Like shared calendars: the other members couldn't open files
      // sealed with this account's key.
      withCreated = withCreated.copyWith(attachments: const []);
      if (!_circles.containsKey(circle)) throw StateError('Family circle not open');
      final own = await (await _store).get(event.id);
      final ownLive = own != null && !own.deleted;
      final fromShared = await _spaceHolding(event.id);
      await _publisher.save(
        circle,
        familyEventItemId(event.id),
        familyEventJson(withCreated, now: DateTime.now()),
      );
      // Only once the new copy is saved: a failed move must not lose it.
      if (ownLive && fromShared == null) await _deleteOwn(event.id);
      if (fromShared != null) await _deleteShared(fromShared, event.id);
      if (inCircle != null && inCircle != circle) await _deleteFromCircle(inCircle, event.id);
      return;
    }
    final target = spaceIdOf(event.calendarId);
    final from = await _spaceHolding(event.id);
    if (target != null) {
      // Attachments are sealed with this account's own key, which the
      // other members don't have, so shared events don't carry them.
      withCreated = withCreated.copyWith(attachments: const []);
      final space = _spaces[target];
      if (space == null) throw StateError('Shared calendar not open');
      final own = await (await _store).get(event.id);
      final movedIn = from == null && own != null && !own.deleted;
      final previous = (await space.store.get(event.id))?.json;
      await _ref.read(ztSpacesProvider.notifier).save(
        target,
        event.id,
        eventsCollection.encode(
          withCreated,
          previous: eventsCollection.owns(previous) ? previous : null,
        ),
      );
      // Only once the new copy is saved: a failed move must not lose the
      // event.
      if (movedIn) await _deleteOwn(event.id);
      if (from != null && from != target) await _deleteShared(from, event.id);
      if (inCircle != null) await _deleteFromCircle(inCircle, event.id);
      _ref.read(sharedRevisionProvider.notifier).bump();
      return;
    }
    final store = await _store;
    final before = await eventsCollection.get(store, event.id);
    await eventsCollection.save(_sync, store, withCreated);
    if (from != null) await _deleteShared(from, event.id); // Moved out.
    if (inCircle != null) await _deleteFromCircle(inCircle, event.id);
    if (before != null) {
      final kept = {for (final a in event.attachments) a['id']};
      await _release([
        for (final a in before.attachments)
          if (!kept.contains(a['id'])) a,
      ]);
    }
  }

  Future<void> _deleteShared(String spaceId, String id) async {
    await _ref.read(ztSpacesProvider.notifier).delete(spaceId, id);
    _ref.read(sharedRevisionProvider.notifier).bump();
  }

  Future<void> deleteEvent(String id) async {
    if (await _circleHolding(id) case final circle?) {
      return _deleteFromCircle(circle, id);
    }
    if (await _spaceHolding(id) case final spaceId?) {
      return _deleteShared(spaceId, id);
    }
    await _deleteOwn(id);
  }

  Future<void> _deleteOwn(String id) async {
    final before = await eventsCollection.get(await _store, id);
    await eventsCollection.delete(_sync, id);
    if (before != null) await _release(before.attachments);
  }

  /// Deletes the files of [attachments] that no other event still holds
  /// (a changed occurrence keeps its series' attachments).
  Future<void> _release(List<Map<String, Object?>> attachments) async {
    if (attachments.isEmpty) return;
    final inUse = {
      for (final e in await eventsCollection.list(await _store))
        for (final a in e.attachments) a['id'],
    };
    final refs = <ZtAttachmentRef>[
      for (final a in attachments)
        if (!inUse.contains(a['id']))
          if (_parseRef(a) case final r?) r,
    ];
    if (refs.isEmpty) return;
    try {
      final files = await _ref.read(ztAttachmentsProvider.future);
      await files.deleteAll(refs);
    } on Object {
      // Locked or offline: an orphan file costs storage, not privacy.
    }
  }

  static ZtAttachmentRef? _parseRef(Map<String, Object?> json) {
    try {
      return ZtAttachmentRef.fromJson(json);
    } on Object {
      return null;
    }
  }

  /// Deletes a series and every changed occurrence of it.
  Future<void> deleteSeries(CalendarEvent series) async {
    for (final e in await allEvents()) {
      if (e.seriesId == series.id) await deleteEvent(e.id);
    }
    await deleteEvent(series.id);
  }

  Future<void> saveCalendar(ZtCalendarInfo calendar) async {
    await calendarsCollection.save(_sync, await _store, calendar);
  }

  /// Deletes a calendar and its events. "Personal" can't be deleted.
  Future<void> deleteCalendar(String id) async {
    if (id == CalendarEvent.defaultCalendarId) return;
    // Shared calendars are left or deleted through SharedCalendarActions.
    if (spaceIdOf(id) != null) return;
    // Family circles belong to ZT Family.
    if (familySpaceIdOf(id) != null) return;
    final store = await _store;
    for (final e in await eventsCollection.list(store)) {
      if (e.calendarId == id) await deleteEvent(e.id);
    }
    await calendarsCollection.delete(_sync, id);
    await feedsCollection.delete(_sync, CalendarFeed.itemIdFor(id));
  }

  /// Applies a series edit or delete (see [SeriesEdits]).
  Future<void> apply(SeriesChange change) async {
    for (final e in change.save) {
      await saveEvent(e);
    }
    for (final id in change.delete) {
      await deleteEvent(id);
    }
  }

  /// Changed occurrences of the series [seriesId].
  Future<List<CalendarEvent>> exceptionsOf(String seriesId) async => [
    for (final e in await allEvents())
      if (e.seriesId == seriesId) e,
  ];

  Future<CalendarEvent?> event(String id) async {
    if (await eventsCollection.get(await _store, id) case final e?) return e;
    for (final MapEntry(:key, :value) in _spaces.entries) {
      if (await eventsCollection.get(value.store, id) case final e?) {
        return e.copyWith(calendarId: sharedCalendarId(key));
      }
    }
    for (final MapEntry(:key, :value) in _circles.entries) {
      if (await value.store.get(familyEventItemId(id)) case final item?) {
        if (readFamilyCircle(key, [item]).events.firstOrNull case final e?) return e;
      }
    }
    return null;
  }

  /// The account's own events, its shared calendars' events and the open
  /// family circles' events.
  Future<List<CalendarEvent>> allEvents() async => [
    ...await eventsCollection.list(await _store),
    for (final MapEntry(:key, :value) in _spaces.entries)
      for (final e in await eventsCollection.list(value.store))
        e.copyWith(calendarId: sharedCalendarId(key)),
    for (final MapEntry(:key, :value) in _circles.entries)
      ...readFamilyCircle(key, await value.store.all()).events,
  ];
}
