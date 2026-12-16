import 'package:zt_quick_add/zt_quick_add.dart' as shared;
import 'package:zt_quick_add/zt_quick_add.dart' show QuickAdd;

export 'package:zt_quick_add/zt_quick_add.dart' show QuickAdd;

/// Reads a typed line ("Lunch with Dana tomorrow at 1") into an event,
/// relative to [now], with Core's shared reader. [dayFirst] reads 3/12 as
/// 3 December (most of the world, Israel included); false reads it as
/// March 12. Calendar has no tags or priorities, so `#` and `!` stay text.
QuickAdd parseQuickAdd(
  String text, {
  required DateTime now,
  int defaultMinutes = 60,
  bool dayFirst = true,
}) => shared.parseQuickAdd(
  text,
  now: now,
  defaultMinutes: defaultMinutes,
  dayFirst: dayFirst,
  readTags: false,
);
