import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:zero_trust_core/zero_trust_core.dart';

import '../app/calendar_settings.dart';
import '../caldav/caldav_bridge.dart';
import '../data/calendar_store.dart';
import '../data/linked_apps.dart';
import '../ics/ics.dart';
import '../ics/import_service.dart';
import '../reminders/reminders.dart';
import '../util/format.dart';
import 'booking_pages_page.dart';
import 'calendars_page.dart';
import 'desktop_bridge_page.dart';
import 'jewish_calendar_page.dart';
import 'meeting_polls_page.dart';
import 'phone_calendar_page.dart';
import 'subscribe_page.dart';
import 'working_hours_tile.dart';
import 'package:zerotrust_calendar/l10n/l10n.dart';

/// "Friday and Saturday": the weekend that "Hide weekends" leaves out.
String _weekendLabel(BuildContext context) {
  final days = weekendDays(context).toList()..sort();
  return context.l10n.twoDays(weekdayName(days.first), weekdayName(days.last));
}

/// The shared Zero-Trust settings screen, with Calendar's own rows.
class CalendarSettingsPage extends ConsumerWidget {
  const CalendarSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(calendarSettingsProvider);
    final ctrl = ref.read(calendarSettingsProvider.notifier);
    final weekStart = s.weekStart;
    // Booking pages and meeting polls are served from the account: events
    // kept on this device only have neither.
    final local = ref.watch(ztLocalVaultOpenProvider);

    final l = context.l10n;
    ListTile open(IconData icon, String title, String subtitle, Widget page) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)),
    );

    return ZtSettingsPage(
      showSyncStatus: true,
      onSignedOut: () async {
        await ref.read(reminderSchedulerProvider).cancelAll();
        if (context.mounted) {
          Navigator.of(context).popUntil((Route<dynamic> r) => r.isFirst);
        }
      },
      privacyPolicyUrl: Uri.parse('https://zerotrust.bz/privacy/'),
      termsUrl: Uri.parse('https://zerotrust.bz/terms/'),
      supportUrl: Uri.parse('https://zerotrust.bz/support/'),
      groups: [
        ZtSettingsGroup(
          id: 'calendars',
          icon: Icons.edit_calendar_outlined,
          title: l.calendars,
          rows: [
            ZtSettingsRow.tile(
              open(
                Icons.edit_calendar_outlined,
                l.calendars,
                l.addRenameRecolourOrHide,
                const CalendarsPage(),
              ),
            ),
            ZtSettingsRow.tile(
              open(
                Icons.public,
                l.holidaysAndSubscribedCalendars,
                l.publicHolidaysSchoolOrTeam,
                const HolidaysPage(),
              ),
            ),
            ZtSettingsRow.tile(
              open(
                Icons.star_border,
                l.jewishCalendar,
                l.jewishCalendarHint,
                const JewishCalendarPage(),
              ),
            ),
          ],
        ),
        ZtSettingsGroup(
          id: 'scheduling',
          icon: Icons.event_available_outlined,
          title: l.settingsScheduling,
          rows: [
            if (!local) ...[
              ZtSettingsRow.tile(
                open(
                  Icons.event_available_outlined,
                  l.bookingPages,
                  l.bookingPagesHint,
                  const BookingPagesPage(),
                ),
              ),
              ZtSettingsRow.tile(
                open(
                  Icons.how_to_vote_outlined,
                  l.meetingPolls,
                  l.meetingPollsHint,
                  const MeetingPollsPage(),
                ),
              ),
            ],
            ZtSettingsRow(
              title: l.workingHours,
              subtitle: l.workingHoursHint,
              child: const WorkingHoursTile(),
            ),
          ],
        ),
        ZtSettingsGroup(
          id: 'views',
          icon: Icons.calendar_view_week_outlined,
          title: l.views,
          rows: [
            ZtSettingsRow.tile(
              ListTile(
                leading: const Icon(Icons.first_page),
                title: Text(l.startOfTheWeek),
                subtitle: Text(
                  weekStart == null
                      ? l.likeYourRegionDay(
                          DateFormat.EEEE().format(
                            DateTime(2024, 1, localeWeekStart(context)),
                          ),
                        )
                      : DateFormat.EEEE().format(DateTime(2024, 1, weekStart)),
                ),
                onTap: () async {
                  final picked = await showDialog<int>(
                    context: context,
                    builder: (d) => SimpleDialog(
                      title: Text(l.startOfTheWeek),
                      children: [
                        for (final v in [
                          0,
                          DateTime.saturday,
                          DateTime.sunday,
                          DateTime.monday,
                        ])
                          SimpleDialogOption(
                            onPressed: () => Navigator.of(d).pop(v),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                v == 0
                                    ? l.likeYourRegion
                                    : DateFormat.EEEE().format(
                                        DateTime(2024, 1, v),
                                      ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                  if (picked != null) {
                    await ctrl.update(
                      (x) => x.copyWith(weekStart: picked == 0 ? null : picked),
                    );
                  }
                },
              ),
            ),
            ZtSettingsRow.tile(
              SwitchListTile(
                secondary: const Icon(Icons.tag),
                title: Text(l.showWeekNumbers),
                subtitle: Text(l.showWeekNumbersHint),
                value: s.showWeekNumbers,
                onChanged: (v) =>
                    ctrl.update((x) => x.copyWith(showWeekNumbers: v)),
              ),
            ),
            ZtSettingsRow.tile(
              SwitchListTile(
                secondary: const Icon(Icons.weekend_outlined),
                title: Text(l.hideWeekends),
                subtitle: Text(l.hideWeekendsHint(_weekendLabel(context))),
                value: s.hideWeekends,
                onChanged: (v) =>
                    ctrl.update((x) => x.copyWith(hideWeekends: v)),
              ),
            ),
          ],
        ),
        ZtSettingsGroup(
          id: 'new_events',
          icon: Icons.timelapse,
          title: l.settingsNewEvents,
          rows: [
            ZtSettingsRow.tile(
              ListTile(
                leading: const Icon(Icons.timelapse),
                title: Text(l.defaultEventLength),
                subtitle: Text(_minutesLabel(s.defaultDuration)),
                onTap: () async {
                  final picked = await _pickFrom(
                    context,
                    l.defaultEventLength,
                    const [15, 30, 45, 60, 90, 120],
                    _minutesLabel,
                  );
                  if (picked != null) {
                    await ctrl.update((x) => x.copyWith(defaultDuration: picked));
                  }
                },
              ),
            ),
            ZtSettingsRow.tile(
              ListTile(
                leading: const Icon(Icons.notifications_outlined),
                title: Text(l.defaultReminder),
                subtitle: Text(
                  s.defaultReminder == null
                      ? l.none
                      : reminderLabel(s.defaultReminder!),
                ),
                onTap: () async {
                  final picked = await _pickFrom(
                    context,
                    l.defaultReminder,
                    const [-1, 0, 5, 10, 15, 30, 60, 24 * 60],
                    (m) => m < 0 ? l.none : reminderLabel(m),
                  );
                  if (picked != null) {
                    await ctrl.update(
                      (x) => x.copyWith(
                        defaultReminder: picked < 0 ? null : picked,
                      ),
                    );
                  }
                },
              ),
            ),
            ZtSettingsRow.tile(
              ListTile(
                leading: const Icon(Icons.notifications_none),
                title: Text(l.defaultAllDayReminder),
                subtitle: Text(
                  s.defaultAllDayReminder == null
                      ? l.none
                      : reminderLabel(s.defaultAllDayReminder!, allDay: true),
                ),
                onTap: () async {
                  final picked = await _pickFrom(
                    context,
                    l.defaultAllDayReminder,
                    const [-1, 0, 24 * 60, 2 * 24 * 60, 7 * 24 * 60],
                    (m) => m < 0 ? l.none : reminderLabel(m, allDay: true),
                  );
                  if (picked != null) {
                    await ctrl.update(
                      (x) => x.copyWith(
                        defaultAllDayReminder: picked < 0 ? null : picked,
                      ),
                    );
                  }
                },
              ),
            ),
          ],
        ),
        ZtSettingsGroup(
          id: 'notifications',
          icon: Icons.notifications_outlined,
          title: l.settingsNotifications,
          rows: [
            ZtSettingsRow.tile(
              SwitchListTile(
                secondary: const Icon(Icons.title),
                title: Text(l.eventTitlesInReminders),
                subtitle: Text(l.offRemindersOnlySayEvent),
                value: s.notificationTitles,
                onChanged: (v) =>
                    ctrl.update((x) => x.copyWith(notificationTitles: v)),
              ),
            ),
            ZtSettingsRow.tile(
              SwitchListTile(
                secondary: const Icon(Icons.widgets_outlined),
                title: Text(l.showDetailsOnTheHome),
                subtitle: Text(l.offTheUpNextWidget),
                value: s.widgetTitles,
                onChanged: (v) =>
                    ctrl.update((x) => x.copyWith(widgetTitles: v)),
              ),
            ),
          ],
        ),
        ZtSettingsGroup(
          id: 'connected_apps',
          icon: Icons.apps_outlined,
          title: l.settingsConnectedApps,
          rows: [
            ZtSettingsRow.tile(
              SwitchListTile(
                secondary: const Icon(Icons.task_alt),
                title: Text(l.showTasksFromZtTasks),
                subtitle: Text(l.tasksWithADueDate),
                value: s.showTasks,
                onChanged: (v) => ctrl.update((x) => x.copyWith(showTasks: v)),
              ),
            ),
            if (s.showTasks)
              ZtSettingsRow.tile(
                SwitchListTile(
                  secondary: const Icon(Icons.done_all),
                  title: Text(l.showCompletedTasks),
                  value: s.showCompletedTasks,
                  onChanged: (v) =>
                      ctrl.update((x) => x.copyWith(showCompletedTasks: v)),
                ),
              ),
            ZtSettingsRow.tile(
              SwitchListTile(
                secondary: const Icon(Icons.cake_outlined),
                title: Text(l.showBirthdaysFromZtContacts),
                value: s.showBirthdays,
                onChanged: (v) =>
                    ctrl.update((x) => x.copyWith(showBirthdays: v)),
              ),
            ),
            ZtSettingsRow.tile(
              ListTile(
                leading: const Icon(Icons.sync),
                title: Text(l.refreshNotesTasksAndContacts),
                subtitle: Text(l.calendarKeepsItsOwnEncrypted),
                onTap: () async {
                  for (final app in LinkedApp.values) {
                    final mirror = ref.read(linkedMirrorProvider(app)).value;
                    await mirror?.refresh();
                  }
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(context.l10n.upToDate)),
                    );
                  }
                },
              ),
            ),
            ZtSettingsRow.tile(
              open(
                Icons.computer,
                l.desktopApps,
                ref.watch(desktopBridgeProvider).enabled
                    ? l.desktopAppsSubtitleOn
                    : l.desktopAppsSubtitleOff,
                const DesktopBridgePage(),
              ),
            ),
            ZtSettingsRow.tile(
              open(
                Icons.phone_android,
                l.showOnThisPhoneX,
                s.phoneCalendarIdsFor(ref.read(ztVaultOwnerProvider)).isEmpty
                    ? l.offForYourWatchCar
                    : l.onForSomeCalendarsCopied,
                const PhoneCalendarPage(),
              ),
            ),
          ],
        ),
      ],
      backupRows: [
        ZtSettingsRow.tile(
          ListTile(
            leading: const Icon(Icons.file_download_outlined),
            title: Text(l.importFromGoogleCalendarOr),
            subtitle: Text(l.anIcsFileOrThe),
            onTap: () => importCalendarFile(context, ref),
          ),
        ),
        ZtSettingsRow.tile(
          ListTile(
            leading: const Icon(Icons.file_upload_outlined),
            title: Text(l.exportAllEventsIcs),
            subtitle: Text(l.unencryptedFileForOtherCalendar),
            onTap: () => _export(context, ref),
          ),
        ),
      ],
    );
  }

  static String _minutesLabel(int m) =>
      m < 60
          ? currentL10n.nMinutes(m)
          : m % 60 == 0
          ? currentL10n.nHours(m ~/ 60)
          : currentL10n.nHoursDecimal('${m / 60}');

  Future<int?> _pickFrom(
    BuildContext context,
    String title,
    List<int> values,
    String Function(int) label,
  ) => showDialog<int>(
    context: context,
    builder: (d) => SimpleDialog(
      title: Text(title),
      children: [
        for (final v in values)
          SimpleDialogOption(
            onPressed: () => Navigator.of(d).pop(v),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(label(v)),
            ),
          ),
      ],
    ),
  );

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(context.l10n.exportEvents),
        content: Text(
          context.l10n.theIcsFileIsNot,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(d).pop(false), child: Text(context.l10n.cancel)),
          TextButton(onPressed: () => Navigator.of(d).pop(true), child: Text(context.l10n.exportLabel)),
        ],
      ),
    );
    if (ok != true) return;
    final events = await ref.read(calendarRepositoryProvider).allEvents();
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/zt-calendar-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.ics',
    );
    await file.writeAsString(Ics.write(events));
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path, mimeType: 'text/calendar')]),
    );
  }
}

/// Picks an .ics file or a Google Takeout .zip and imports it.
Future<void> importCalendarFile(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final help = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(context.l10n.importEvents),
      content: Text(
        context.l10n.fromGoogleCalendarGoTo,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(d).pop(false), child: Text(context.l10n.cancel)),
        FilledButton(onPressed: () => Navigator.of(d).pop(true), child: Text(context.l10n.chooseFile)),
      ],
    ),
  );
  if (help != true) return;
  final files = await FilePicker.pickFiles(dialogTitle: currentL10n.chooseAnIcsOrZip);
  if (files.isEmpty) return;
  try {
    final picked = <(String, Uint8List)>[
      for (final f in files) (f.name, await f.readAsBytes()),
    ];
    final repo = ref.read(calendarRepositoryProvider);
    final plan = IcsImportPlan.build(
      files: picked,
      existing: await repo.allEvents(),
      calendars: await ref.read(calendarsProvider.future),
    );
    for (final c in plan.newCalendars) {
      await repo.saveCalendar(c);
    }
    for (final e in [...plan.updatedSeries, ...plan.events]) {
      await repo.saveEvent(e);
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${currentL10n.importedNEvents(plan.events.length)}'
          '${plan.newCalendars.isEmpty ? '' : currentL10n.intoNewCalendars(plan.newCalendars.length)}'
          '${plan.skipped == 0 ? '' : currentL10n.skippedAlreadyHere(plan.skipped)}.',
        ),
      ),
    );
  } on Object catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(currentL10n.couldNotImportFile('$e'))));
  }
}
