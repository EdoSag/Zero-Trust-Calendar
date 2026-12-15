import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../app/calendar_settings.dart';
import '../data/entries.dart';
import '../util/day_layout.dart';
import '../util/format.dart';
import 'entry_widgets.dart';
import 'jewish_calendar_page.dart';
import 'navigation.dart';
import 'package:zerotrust_calendar/l10n/l10n.dart';

const double _hourHeight = 56;
const double _gutter = 52;

/// Drags snap to quarter hours.
const int _snapMinutes = 15;

int _snap(double minutes) =>
    (minutes / _snapMinutes).round() * _snapMinutes;

/// An event being dragged to a new time (or resized), before it's saved.
class _Drag {
  _Drag(this.entry, {required this.resize, required this.origin});
  final CalendarEntry entry;
  final bool resize;

  /// Where the finger went down (global).
  final Offset origin;
  int minutes = 0;
  int days = 0;

  DateTime get start => resize
      ? entry.start
      : entry.start.add(Duration(days: days, minutes: minutes));

  DateTime get end {
    if (!resize) return entry.end.add(Duration(days: days, minutes: minutes));
    final e = entry.end.add(Duration(minutes: minutes));
    final min = entry.start.add(const Duration(minutes: _snapMinutes));
    return e.isBefore(min) ? min : e;
  }

  bool get changed => minutes != 0 || days != 0;
}

/// Day, 3-day and week views: day columns over a 24-hour timeline, with
/// all-day entries in a strip on top. Swipe for the next days; tap an empty
/// hour to add an event there.
class TimelineView extends ConsumerStatefulWidget {
  const TimelineView({super.key, required this.days, required this.onOpenDay});

  /// 1, 3 or 7. A 7-day view starts on the week's first day.
  final int days;
  final void Function(DateTime day) onOpenDay;

  @override
  ConsumerState<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends ConsumerState<TimelineView> {
  static const _origin = 10000;
  DateTime? _anchorOrNull;
  DateTime get _anchor => _anchorOrNull!;
  late PageController _pages;

  /// Shared by all pages, so swiping keeps the hours in view.
  double _scrollOffset = _hourHeight * 7.5;

  @override
  void initState() {
    super.initState();
    _pages = PageController(initialPage: _origin);
    final now = DateTime.now();
    // Working hours, or the current time when that is later.
    _scrollOffset = _hourHeight * (now.hour - 1.5).clamp(7, 16);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Needs the locale (week start), so not in initState.
    _anchorOrNull ??= _pageStart(ref.read(focusedDayProvider));
  }

  @override
  void didUpdateWidget(TimelineView old) {
    super.didUpdateWidget(old);
    if (old.days != widget.days) {
      _anchorOrNull = _pageStart(ref.read(focusedDayProvider));
      _pages.dispose();
      _pages = PageController(initialPage: _origin);
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  DateTime _pageStart(DateTime day) {
    if (widget.days == 7) {
      final settings = ref.read(calendarSettingsProvider);
      return startOfWeek(day, weekStartOf(context, settings));
    }
    return dayOf(day);
  }

  DateTime _startFor(int page) => addDays(_anchor, (page - _origin) * widget.days);

  int _pageFor(DateTime day) {
    final diff = (dayOf(day).difference(_anchor).inHours / 24).round();
    return _origin + (diff / widget.days).floor();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(focusedDayProvider, (_, DateTime day) {
      final target = _pageFor(day);
      if (_pages.hasClients && _pages.page?.round() != target) {
        _pages.jumpToPage(target);
      }
    });
    return PageView.builder(
      controller: _pages,
      onPageChanged: (page) {
        final start = _startFor(page);
        final focused = ref.read(focusedDayProvider);
        final end = addDays(start, widget.days);
        if (focused.isBefore(start) || !focused.isBefore(end)) {
          final today = dayOf(DateTime.now());
          ref.read(focusedDayProvider.notifier).set(
            !today.isBefore(start) && today.isBefore(end) ? today : start,
          );
        }
      },
      itemBuilder: (context, page) => _TimelinePage(
        start: _startFor(page),
        days: widget.days,
        initialOffset: _scrollOffset,
        onScrolled: (o) => _scrollOffset = o,
        onOpenDay: widget.onOpenDay,
      ),
    );
  }
}

class _TimelinePage extends ConsumerStatefulWidget {
  const _TimelinePage({
    required this.start,
    required this.days,
    required this.initialOffset,
    required this.onScrolled,
    required this.onOpenDay,
  });

  final DateTime start;
  final int days;
  final double initialOffset;
  final ValueChanged<double> onScrolled;
  final void Function(DateTime day) onOpenDay;

  @override
  ConsumerState<_TimelinePage> createState() => _TimelinePageState();
}

class _TimelinePageState extends ConsumerState<_TimelinePage> {
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: widget.initialOffset,
  );
  Timer? _tick;
  _Drag? _drag;
  double _columnWidth = 1;

  void _startDrag(CalendarEntry entry, Offset origin, {required bool resize}) {
    HapticFeedback.selectionClick();
    setState(() => _drag = _Drag(entry, resize: resize, origin: origin));
  }

  void _updateDrag(Offset position) {
    final d = _drag;
    if (d == null) return;
    final delta = position - d.origin;
    final minutes = _snap(delta.dy / _hourHeight * 60);
    final days = d.resize || widget.days == 1 ? 0 : _dayShift(d.entry.start, (delta.dx / _columnWidth).round());
    if (minutes != d.minutes || days != d.days) {
      setState(() {
        d.minutes = minutes;
        d.days = days;
      });
    }
  }

  /// The days shown: all of them, or a week without its weekend.
  List<DateTime> _visibleDays() {
    final all = [for (var i = 0; i < widget.days; i++) addDays(widget.start, i)];
    if (widget.days != 7 || !ref.read(calendarSettingsProvider).hideWeekends) return all;
    final weekend = weekendDays(context);
    return [for (final d in all) if (!weekend.contains(d.weekday)) d];
  }

  /// How many days an event starting on [from] moves when dragged
  /// [columns] columns over (hidden weekend days are jumped).
  int _dayShift(DateTime from, int columns) {
    if (columns == 0) return 0;
    final days = _visibleDays();
    final at = days.indexWhere((d) => sameDay(d, from));
    if (at < 0) return columns;
    final to = (at + columns).clamp(0, days.length - 1);
    return (days[to].difference(days[at]).inHours / 24).round();
  }

  Future<void> _endDrag() async {
    final d = _drag;
    setState(() => _drag = null);
    if (d == null || !d.changed) return;
    await moveEntry(context, ref, d.entry, d.start, d.end);
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() => widget.onScrolled(_scroll.offset));
    // Moves the "now" line.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final settings = ref.watch(calendarSettingsProvider);
    final days = _visibleDays();
    // The number of the week row the first day sits in, as in the month view.
    final week = weekNumberOfRow(startOfWeek(days.first, weekStartOf(context, settings)));
    final range = DateRange(widget.start, addDays(widget.start, widget.days));
    final entries = ref.watch(entriesProvider(range)).value ?? const [];
    final allDay = entries.where((e) => e.spansDays).toList();
    final timed = entries.where((e) => !e.spansDays).toList();
    final today = dayOf(DateTime.now());

    return Column(
      children: [
        // Day headers, with the week number over the hours.
        Row(
          children: [
            SizedBox(
              width: _gutter,
              child: settings.showWeekNumbers
                  ? Text(
                        context.l10n.weekNumberLong(week),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      )
                  : null,
            ),
            for (final d in days)
              Expanded(
                child: InkWell(
                  onTap: widget.days == 1 ? null : () => widget.onOpenDay(d),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Column(
                      children: [
                        Text(
                          DateFormat.E().format(d),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: d == today ? scheme.primary : scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: d == today
                              ? BoxDecoration(color: scheme.primary, shape: BoxShape.circle)
                              : null,
                          child: Text(
                            '${d.day}',
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: d == today ? scheme.onPrimary : scheme.onSurface,
                            ),
                          ),
                        ),
                        if (settings.hebrewDates)
                          Text(
                            widget.days > 3
                                ? hebrewCellLabel(context, d)
                                : hebrewDateLabel(context, d, withYear: widget.days == 1),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        // All-day strip.
        if (allDay.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 92),
            child: SingleChildScrollView(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(width: _gutter),
                  for (final d in days)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: Column(
                          children: [
                            for (final e in allDay)
                              if (e.coversDay(d))
                                EntryChip(
                                  entry: e,
                                  dense: widget.days > 3,
                                  onTap: () => openEntry(context, ref, e),
                                ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: SingleChildScrollView(
            controller: _scroll,
            child: SizedBox(
              height: _hourHeight * 24,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: _gutter,
                    child: Stack(
                      children: [
                        for (var h = 1; h < 24; h++)
                          PositionedDirectional(
                            top: h * _hourHeight - 7,
                            end: 6,
                            child: Text(
                              formatHour(context, h),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  for (final d in days)
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, c) {
                          _columnWidth = c.maxWidth;
                          return _DayColumn(
                            day: d,
                            isToday: d == today,
                            entries: [for (final e in timed) if (e.coversDay(d)) e],
                            compact: widget.days > 3,
                            drag: _drag,
                            onDragStart: _startDrag,
                            onDragUpdate: _updateDrag,
                            onDragEnd: _endDrag,
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DayColumn extends ConsumerWidget {
  const _DayColumn({
    required this.day,
    required this.isToday,
    required this.entries,
    required this.compact,
    required this.drag,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final DateTime day;
  final bool isToday;
  final List<CalendarEntry> entries;
  final bool compact;
  final _Drag? drag;
  final void Function(CalendarEntry, Offset, {required bool resize}) onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final dayEnd = addDays(day, 1);
    final placements = layoutDay([
      for (final e in entries)
        (
          e,
          e.start.isBefore(day) ? day : e.start,
          e.end.isAfter(dayEnd) ? dayEnd : e.end,
        ),
    ]);
    double y(DateTime t) =>
        (t.difference(day).inMinutes / 60).clamp(0, 24) * _hourHeight;
    final now = DateTime.now();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final ghost = drag;
        final showGhost = ghost != null &&
            ghost.start.isBefore(dayEnd) &&
            ghost.end.isAfter(day);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final hour = (details.localPosition.dy / _hourHeight).floor().clamp(0, 23);
            final half = (details.localPosition.dy % _hourHeight) >= _hourHeight / 2;
            createEvent(
              context,
              start: DateTime(day.year, day.month, day.day, hour, half ? 30 : 0),
            );
          },
          // Long-press an empty slot: a new event at that quarter hour.
          onLongPressStart: (details) {
            HapticFeedback.selectionClick();
            final minutes = (details.localPosition.dy / _hourHeight * 60 / _snapMinutes)
                    .floor() *
                _snapMinutes;
            createEvent(
              context,
              start: day.add(Duration(minutes: minutes.clamp(0, 24 * 60 - _snapMinutes))),
            );
          },
          child: Stack(
            children: [
              // Hour lines.
              for (var h = 0; h < 24; h++)
                Positioned(
                  top: h * _hourHeight,
                  left: 0,
                  right: 0,
                  child: Container(
                    height: 0.5,
                    color: scheme.outlineVariant.withValues(alpha: 0.7),
                  ),
                ),
              Positioned(
                top: 0,
                bottom: 0,
                left: 0,
                child: Container(width: 0.5, color: scheme.outlineVariant),
              ),
              for (final p in placements)
                PositionedDirectional(
                  top: y(p.start) + 1,
                  height: (y(p.end) - y(p.start)).clamp(18.0, double.infinity) - 2,
                  start: width / p.columns * p.column + 1,
                  width: width / p.columns - 2,
                  child: Opacity(
                    opacity: identical(drag?.entry, p.item) ? 0.35 : 1,
                    child: _TimedBlock(
                      entry: p.item,
                      compact: compact,
                      onDragStart: onDragStart,
                      onDragUpdate: onDragUpdate,
                      onDragEnd: onDragEnd,
                    ),
                  ),
                ),
              if (showGhost)
                Positioned(
                  top: y(ghost.start.isBefore(day) ? day : ghost.start) + 1,
                  height: (y(ghost.end.isAfter(dayEnd) ? dayEnd : ghost.end) -
                              y(ghost.start.isBefore(day) ? day : ghost.start))
                          .clamp(18.0, double.infinity) -
                      2,
                  left: 1,
                  right: 1,
                  child: IgnorePointer(
                    child: _DragGhost(drag: ghost),
                  ),
                ),
              if (isToday)
                Positioned(
                  top: y(now) - 1,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: scheme.error,
                            shape: BoxShape.circle,
                          ),
                        ),
                        Expanded(child: Container(height: 2, color: scheme.error)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Where a dragged event will land, with its new times.
class _DragGhost extends StatelessWidget {
  const _DragGhost({required this.drag});
  final _Drag drag;

  @override
  Widget build(BuildContext context) {
    final color = eventColor(drag.entry.color);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Theme.of(context).colorScheme.onSurface, width: 1.5),
        boxShadow: const [BoxShadow(blurRadius: 6, color: Colors.black26)],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Text(
          '${formatSpan(context, drag.start, drag.end, false)}\n${drag.entry.title}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: onColor(color),
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _TimedBlock extends ConsumerWidget {
  const _TimedBlock({
    required this.entry,
    required this.compact,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final CalendarEntry entry;
  final bool compact;
  final void Function(CalendarEntry, Offset, {required bool resize}) onDragStart;
  final ValueChanged<Offset> onDragUpdate;
  final VoidCallback onDragEnd;

  /// Your own events move; tasks, birthdays and subscribed calendars
  /// don't. A Planner block moves too, and is then locked where it was put;
  /// a block that is done is history and stays.
  bool get _movable =>
      entry.kind == EntryKind.event &&
      !(entry.plan?.done ?? false) &&
      !(entry.event?.readOnly ?? true);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = eventColor(entry.color);
    final fg = onColor(color);
    // Tasks and the Planner's blocks are drawn light, so fixed events
    // stand out from what can still move.
    final isTask = entry.kind == EntryKind.task || entry.plan != null;
    final block = _block(context, ref, color, fg, isTask);
    if (!_movable) return block;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onLongPressStart: (d) => onDragStart(entry, d.globalPosition, resize: false),
          onLongPressMoveUpdate: (d) => onDragUpdate(d.globalPosition),
          onLongPressEnd: (_) => onDragEnd(),
          onLongPressCancel: onDragEnd,
          child: block,
        ),
        // Drag the bottom edge to change the end time. This strip lies over
        // the block and takes every touch on it, so it also answers the
        // block's own tap and long press: on a short block it is most of
        // the block, and a touch it left alone went to the empty slot
        // behind and started a new event.
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 14,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => openEntry(context, ref, entry),
            onLongPressStart: (d) => onDragStart(entry, d.globalPosition, resize: false),
            onLongPressMoveUpdate: (d) => onDragUpdate(d.globalPosition),
            onLongPressEnd: (_) => onDragEnd(),
            onLongPressCancel: onDragEnd,
            onVerticalDragStart: (d) => onDragStart(entry, d.globalPosition, resize: true),
            onVerticalDragUpdate: (d) => onDragUpdate(d.globalPosition),
            onVerticalDragEnd: (_) => onDragEnd(),
            onVerticalDragCancel: onDragEnd,
            child: Semantics(
              label: context.l10n.dragToChangeTheEnd,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  width: 18,
                  height: 3,
                  margin: const EdgeInsets.only(bottom: 3),
                  decoration: BoxDecoration(
                    color: (isTask ? Theme.of(context).colorScheme.onSurface : fg)
                        .withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _block(
    BuildContext context,
    WidgetRef ref,
    Color color,
    Color fg,
    bool isTask,
  ) {
    return Semantics(
      button: true,
      label: '${entry.title}, ${formatSpan(context, entry.start, entry.end, false)}',
      excludeSemantics: true,
      child: Material(
        color: isTask ? color.withValues(alpha: 0.25) : color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: entry.plan != null ? BorderSide(color: color) : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openEntry(context, ref, entry),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: LayoutBuilder(
              builder: (context, c) {
                final tall = c.maxHeight > 34;
                final textColor = isTask
                    ? Theme.of(context).colorScheme.onSurface
                    : fg;
                final mark = entry.plan == null ? null : entryIcon(entry);
                final title = Text(
                  entry.title,
                  maxLines: tall ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: textColor,
                    fontSize: compact ? 11 : 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.15,
                    decoration: (entry.task?.completed ?? false)
                        ? TextDecoration.lineThrough
                        : entryDecoration(entry),
                  ),
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (mark != null && c.maxWidth > 44)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 3, top: 1),
                            child: Icon(mark, size: 12, color: textColor),
                          ),
                          Expanded(child: title),
                        ],
                      )
                    else
                      title,
                    if (tall && !compact)
                      Text(
                        [
                          formatSpan(context, entry.start, entry.end, false),
                          if ((entry.event?.location ?? '').isNotEmpty)
                            entry.event!.location,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: textColor.withValues(alpha: 0.85),
                          fontSize: 11,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
