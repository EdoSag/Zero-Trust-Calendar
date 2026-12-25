import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zt_qr_scan/zt_qr_scan.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart';

import '../data/calendar_store.dart';
import '../data/find_a_time.dart';
import '../data/shared_calendars.dart';
import '../model/calendar_event.dart' show ZtCalendarInfo, calendarPalette;
import '../planner/planner_controller.dart';
import '../util/format.dart';
import 'find_a_time_page.dart';
import 'package:zerotrust_calendar/l10n/l10n.dart';

// The people, invite, code-compare, join and waiting screens are Core's
// shared ones (zt_sharing_ui), in Calendar's words, and the QR scan is
// Core's zt_qr_scan page. What is about calendars stays here: the create
// dialog (name, your name and colour), this member's colour and
// visibility, rename, busy times and "Find a time".

/// Calendar's words on the shared sharing screens ("Admin", "Leave
/// calendar", its invite and join texts).
class CalendarSharingStrings extends ZtSharingStrings {
  CalendarSharingStrings(super.base, this._l) : super.from();

  final AppL10n _l;

  @override
  String get cancel => _l.cancel;
  @override
  String get later => _l.later;
  @override
  String get done => _l.done;
  @override
  String get needsInternet => _l.needsInternet;
  @override
  String get gone => _l.sharedCalendarGone;
  @override
  String get waitingToJoin => _l.waitingToJoin;
  @override
  String get waitingExplain => _l.waitingToJoinBody;
  @override
  String get e2e => '${_l.roleMemberHint} ${_l.roleAdminHint}';
  @override
  String people(int count) => _l.nMembers(count);
  @override
  String youName(String name) => _l.memberYou(name);
  @override
  String get owner => _l.roleAdmin;
  @override
  String get member => _l.roleMember;
  @override
  String get makeOwner => _l.makeAdmin;
  @override
  String get makeMember => _l.makeMember;
  @override
  String get remove => _l.remove;
  @override
  String removeQ(String name) => _l.removeMemberTitle(name);
  @override
  String removeExplain(String title) => _l.removeMemberBody;
  @override
  String get invitePeople => _l.invitePeople;
  @override
  String get leave => _l.leaveCalendar;
  @override
  String leaveQ(String title) => _l.leaveCalendarTitle(title);
  @override
  String get leaveExplain => _l.leaveCalendarBody;
  @override
  String get deleteForEveryone => _l.deleteForEveryone;
  @override
  String deleteQ(String title) => _l.deleteForEveryoneTitle(title);
  @override
  String get deleteExplain => _l.deleteForEveryoneBody;
  @override
  String inviteTo(String title) => _l.inviteTo(title);
  @override
  String inviteIntro(String app) => _l.inviteIntro;
  @override
  String get inviteAsOwner => _l.inviteAsAdmin;
  // What Calendar said under its Member / Admin choice, both lines.
  @override
  String get inviteAsOwnerHint => '${_l.roleAdminHint} ${_l.roleMemberHint}';
  @override
  String get createInvite => _l.createInvite;
  @override
  String inviteReady(String app) => _l.inviteReady;
  @override
  String get inviteQr => _l.inviteQr;
  @override
  String get copyLink => _l.copyLink;
  @override
  String get linkCopied => _l.linkCopied;
  @override
  String get sendLink => _l.shareLink;
  @override
  String inviteMessage(String title, String app, String link) =>
      _l.inviteMessage(title, link);
  @override
  String get inviteNextSteps => _l.inviteNextSteps;
  @override
  String get checkForAnswers => _l.checkForAnswers;
  @override
  String joinRequest(String name) => _l.joinRequest(name);
  @override
  String get joinRequestHint => _l.joinRequestHint;
  @override
  String confirmJoinTitle(String name, String title) =>
      _l.confirmJoinTitle(name, title);
  @override
  String get confirmJoinBody => _l.confirmJoinBody;
  @override
  String get codesMatch => _l.codesMatch;
  @override
  String get codesDiffer => _l.codesDiffer;
  @override
  String joined(String name) => _l.joinedCalendar(name);
  @override
  String get joinTitle => _l.joinSharedCalendar;
  @override
  String get joinIntro => _l.joinIntro;
  @override
  String get inviteLink => _l.inviteLink;
  @override
  String get scanQr => _l.scanQr;
  @override
  String get yourName => _l.yourName;
  @override
  String get yourNameHint => _l.yourNameHint;
  @override
  String get nameRequired => _l.requiredField;
  @override
  String get join => _l.join;
  @override
  String get joinCodeTitle => _l.joinCodeTitle;
  @override
  String get joinCodeBody => _l.joinCodeBody;
  @override
  String get inviteOtherApp => _l.inviteOtherApp;
  @override
  String inviteInvalid(String app) => _l.inviteInvalid;
  @override
  String get inviteUsed => _l.inviteUsed;
  @override
  String get name => _l.name;
  @override
  String get save => _l.save;
}

/// Calendar's words for the shared sharing screens below [child]: put
/// above the app's routes (the app frame's builder), so pushed pages and
/// dialogs have them too. The pages here wrap themselves in it as well.
Widget calendarSharingScope(Widget child) =>
    ZtSharingStringsScope(strings: _calendarStrings, child: child);

ZtSharingStrings _calendarStrings(BuildContext context, ZtSharingStrings base) =>
    CalendarSharingStrings(base, context.l10n);

/// Bumps Calendar's revision, so its screens read the shared calendars
/// again at once (after member changes, someone let in or turned down,
/// joining or leaving).
void _changed(WidgetRef ref) => ref.read(sharedRevisionProvider.notifier).bump();

void _snack(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 4)),
    );
}

/// The name this account already uses in its shared calendars, to suggest
/// it again.
String _myKnownName(WidgetRef ref) {
  try {
    final me = ref.read(accountServiceProvider).currentUserId;
    for (final c in ref.read(sharedCalendarsProvider).value ?? const []) {
      for (final m in c.members) {
        if (m.userId == me && m.name.trim().isNotEmpty) return m.name;
      }
    }
  } on Object {
    // Signed out or offline: no suggestion.
  }
  return '';
}

/// Asks for the calendar's name, colour and how the others will see this
/// account, then makes the shared calendar. [family] suggests "Family".
Future<void> createSharedCalendar(
  BuildContext context,
  WidgetRef ref, {
  bool family = false,
}) async {
  final l = context.l10n;
  final name = TextEditingController(text: family ? l.familyCalendarName : '');
  final myName = TextEditingController(text: _myKnownName(ref));
  final form = GlobalKey<FormState>();
  var color = family ? 0xFF10B981 : 0xFF3B82F6;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) => AlertDialog(
        title: Text(family ? l.newFamilyCalendar : l.newSharedCalendar),
        content: Form(
          key: form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.sharedCalendarIntro),
                const SizedBox(height: 12),
                TextFormField(
                  controller: name,
                  autofocus: !family,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: l.name),
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ? l.requiredField : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: myName,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: l.yourName,
                    helperText: l.yourNameHint,
                    helperMaxLines: 3,
                  ),
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ? l.requiredField : null,
                ),
                const SizedBox(height: 16),
                _Palette(
                  color: color,
                  onPick: (c) => setState(() => color = c),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l.cancel),
          ),
          TextButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.of(dialog).pop(true);
            },
            child: Text(l.create),
          ),
        ],
      ),
    ),
  );
  final calendarName = name.text.trim();
  final me = myName.text.trim();
  name.dispose();
  myName.dispose();
  if (ok != true || !context.mounted) return;
  try {
    final id = await ref
        .read(sharedCalendarActionsProvider)
        .create(name: calendarName, color: color, myName: me, family: family);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => InvitePage(spaceId: spaceIdOf(id)!),
      ),
    );
  } on Object {
    if (context.mounted) _snack(context, l.needsInternet);
  }
}

class _Palette extends StatelessWidget {
  const _Palette({required this.color, required this.onPick});
  final int color;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final c in calendarPalette)
        Semantics(
          button: true,
          selected: c == color,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => onPick(c),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: Color(c),
                shape: BoxShape.circle,
              ),
              child: c == color
                  ? Icon(Icons.check, size: 18, color: onColor(Color(c)))
                  : null,
            ),
          ),
        ),
    ],
  );
}

/// One shared calendar: the shared people screen (members, invites, the
/// code to compare while waiting, leave and delete) with Calendar's own
/// rows (rename, this member's own colour and visibility, busy times and
/// "Find a time") and privacy note.
class SharedCalendarPage extends ConsumerWidget {
  const SharedCalendarPage({super.key, required this.spaceId, this.inviteNow = false});
  final String spaceId;

  /// Opens the invite right away (just made).
  final bool inviteNow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final shared = (ref.watch(sharedCalendarsProvider).value ?? const [])
        .where((c) => c.spaceId == spaceId)
        .firstOrNull;
    final mine = (ref.watch(calendarsProvider).value ?? const [])
        .where((c) => c.id == sharedCalendarId(spaceId))
        .firstOrNull;
    final name = mine?.name ?? shared?.info.name ?? '';
    return calendarSharingScope(
      ZtSpacePage(
        spaceId: spaceId,
        title: name,
        inviteNow: inviteNow,
        settings: (context, _) => shared == null || shared.waiting
            ? const []
            : _rows(context, ref, shared, mine, name),
        note: l.sharedPrivacyNote,
        onChanged: () => _changed(ref),
        // Forget this member's own colour and hidden choice.
        onLeft: ({required bool deleted}) =>
            ref.read(sharedCalendarActionsProvider).forgetChoice(spaceId),
      ),
    );
  }

  List<Widget> _rows(
    BuildContext context,
    WidgetRef ref,
    SharedCalendar shared,
    ZtCalendarInfo? mine,
    String name,
  ) {
    final l = context.l10n;
    final me = ref.read(accountServiceProvider).currentUserId;
    final color = mine?.color ?? shared.info.color;
    final members = shared.members;
    return [
      ListTile(
        leading: Icon(
          shared.family ? Icons.family_restroom : Icons.group,
          color: Color(color),
        ),
        title: Text(name),
        subtitle: Text(
          shared.isAdmin ? l.sharedYouAreAdmin : l.sharedYouAreMember,
        ),
        trailing: shared.isAdmin ? const Icon(Icons.edit_outlined) : null,
        onTap: shared.isAdmin ? () => _rename(context, ref, shared, name) : null,
      ),
      ListTile(
        leading: Icon(Icons.palette_outlined, color: Color(color)),
        title: Text(l.myColour),
        subtitle: Text(l.myColourHint),
        onTap: () => _pickColour(context, ref, mine, shared),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.visibility_outlined),
        title: Text(l.showInMyCalendar),
        value: !(mine?.hidden ?? false),
        onChanged: (show) => ref
            .read(sharedCalendarActionsProvider)
            .saveMyChoice(_choice(mine, shared).copyWith(hidden: !show)),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.event_busy_outlined),
        title: Text(l.shareBusyTimes),
        subtitle: Text(l.shareBusyTimesHint),
        // The busy item in the space is the switch, so all of this
        // account's phones agree on it.
        value: shared.busy.any((b) => b.userId == me),
        onChanged: (on) => _setSharingBusy(context, ref, shared, on),
      ),
      ListTile(
        leading: const Icon(Icons.manage_search),
        title: Text(l.findATime),
        subtitle: Text(
          l.findATimeSharing(
            shared.busy
                .where((b) => members.any((m) => m.userId == b.userId))
                .length,
            members.length,
          ),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => FindATimePage(spaceId: spaceId),
          ),
        ),
      ),
      const Divider(),
    ];
  }

  ZtCalendarInfo _choice(ZtCalendarInfo? mine, SharedCalendar shared) =>
      ZtCalendarInfo(
        id: shared.id,
        name: shared.info.name,
        color: mine?.color ?? shared.info.color,
        hidden: mine?.hidden ?? false,
      );

  Future<void> _pickColour(
    BuildContext context,
    WidgetRef ref,
    ZtCalendarInfo? mine,
    SharedCalendar shared,
  ) async {
    final picked = await showDialog<int>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(context.l10n.myColour),
        content: _Palette(
          color: mine?.color ?? shared.info.color,
          onPick: (c) => Navigator.of(d).pop(c),
        ),
      ),
    );
    if (picked == null) return;
    await ref
        .read(sharedCalendarActionsProvider)
        .saveMyChoice(_choice(mine, shared).copyWith(color: picked));
  }


  Future<void> _setSharingBusy(
    BuildContext context,
    WidgetRef ref,
    SharedCalendar shared,
    bool on,
  ) async {
    final actions = ref.read(sharedCalendarActionsProvider);
    final messenger = ScaffoldMessenger.of(context);
    final l = context.l10n;
    try {
      if (on) {
        await actions.publishBusy(
          shared.spaceId,
          busyBlocks(
            events: [
              ...?ref.read(eventsProvider).value,
              ...ref.read(sharedEventsProvider),
            ],
            calendars:
                ref.read(calendarsProvider).value ??
                const [ZtCalendarInfo.personal],
            from: dayOf(DateTime.now()),
            exceptCalendarId: shared.id,
            plannedBusy: ref.read(plannerSettingsProvider).value?.blocksBusy ?? false,
          ),
        );
      } else {
        await actions.withdrawBusy(shared.spaceId);
      }
    } on Object catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(l.couldNotSave('$e')),
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }
  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    SharedCalendar shared,
    String current,
  ) async {
    final l = context.l10n;
    final name = TextEditingController(text: shared.info.name);
    var color = shared.info.color;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setState) => AlertDialog(
          title: Text(l.editCalendar),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: name,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: l.name),
                ),
                const SizedBox(height: 12),
                Text(l.sharedRenameHint),
                const SizedBox(height: 12),
                _Palette(
                  color: color,
                  onPick: (c) => setState(() => color = c),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(d).pop(false),
              child: Text(l.cancel),
            ),
            TextButton(
              onPressed: () => Navigator.of(d).pop(true),
              child: Text(l.save),
            ),
          ],
        ),
      ),
    );
    final text = name.text.trim();
    name.dispose();
    if (ok != true) return;
    try {
      await ref
          .read(sharedCalendarActionsProvider)
          .saveInfo(
            shared.spaceId,
            name: text.isEmpty ? current : text,
            color: color,
            family: shared.family,
          );
    } on Object {
      if (context.mounted) _snack(context, l.needsInternet);
    }
  }
}

/// Invites someone to a shared calendar: a link to send, or a QR code to
/// scan in person, as a member or an admin. Then shows who answered, to
/// confirm with the code (the shared [ZtInvitePage], in Calendar's words).
class InvitePage extends ConsumerWidget {
  const InvitePage({super.key, required this.spaceId});
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name =
        (ref.watch(calendarsProvider).value ?? const [])
            .where((c) => c.id == sharedCalendarId(spaceId))
            .firstOrNull
            ?.name ??
        '';
    return calendarSharingScope(
      ZtInvitePage(spaceId: spaceId, title: name, onChanged: () => _changed(ref)),
    );
  }
}

/// The invite link a scanned code holds, or a [FormatException] for any
/// other code: the scan page then keeps scanning and says so. Which app the
/// invite is for is checked on the join page, which says so too.
String? readInviteCode(ZtScannedCode code) {
  SpaceInviteLink.parse(code.text);
  return code.text;
}

/// Scans a shared calendar's invite with the suite's QR scan page; the
/// link, or null when the person went back. [scanView] lets tests pass a
/// camera of their own.
Future<String?> scanInvite(BuildContext context, {ZtScanViewBuilder? scanView}) {
  final l = context.l10n;
  return Navigator.of(context).push<String>(
    MaterialPageRoute<String>(
      builder: (_) => ZtQrScanPage<String>(
        accept: readInviteCode,
        title: l.scanQr,
        wrongCode: l.inviteInvalid,
        scanView: scanView,
      ),
    ),
  );
}

/// Joins a shared calendar from an invite link (pasted, scanned, or opened
/// from a message), then shows the code to compare with the admin (the
/// shared [ZtJoinSpacePage], in Calendar's words). The name suggested is
/// the one this account already uses in its shared calendars; like
/// before, it isn't kept anywhere else.
class JoinCalendarPage extends ConsumerWidget {
  const JoinCalendarPage({super.key, this.initialLink, this.scanView});
  final String? initialLink;

  /// For tests: a camera of their own for the scan page.
  final ZtScanViewBuilder? scanView;

  @override
  Widget build(BuildContext context, WidgetRef ref) => calendarSharingScope(
    ZtJoinSpacePage(
      initialLink: initialLink,
      scan: (context) => scanInvite(context, scanView: scanView),
      readName: (ref) async => _myKnownName(ref),
      saveName: (_, _) async {},
      onJoined: (_) => _changed(ref),
    ),
  );
}

/// The calendars page's "+" choices.
Future<void> showNewCalendarChoices(
  BuildContext context,
  WidgetRef ref, {
  required VoidCallback newCalendar,
}) async {
  // Sharing goes through the account: events kept on this device only can
  // go in a new calendar of their own and nothing else.
  if (ref.read(ztLocalVaultOpenProvider)) return newCalendar();
  return _showNewCalendarSheet(context, ref, newCalendar: newCalendar);
}

Future<void> _showNewCalendarSheet(
  BuildContext context,
  WidgetRef ref, {
  required VoidCallback newCalendar,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (sheet) {
    final l = context.l10n;
    void go(VoidCallback action) {
      Navigator.of(sheet).pop();
      action();
    }

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.calendar_month_outlined),
            title: Text(l.newCalendar),
            subtitle: Text(l.newCalendarHint),
            onTap: () => go(newCalendar),
          ),
          ListTile(
            leading: const Icon(Icons.group_add_outlined),
            title: Text(l.newSharedCalendar),
            subtitle: Text(l.newSharedCalendarHint),
            onTap: () => go(() => createSharedCalendar(context, ref)),
          ),
          ListTile(
            leading: const Icon(Icons.family_restroom),
            title: Text(l.newFamilyCalendar),
            subtitle: Text(l.newFamilyCalendarHint),
            onTap: () =>
                go(() => createSharedCalendar(context, ref, family: true)),
          ),
          ListTile(
            leading: const Icon(Icons.qr_code_scanner),
            title: Text(l.joinSharedCalendar),
            subtitle: Text(l.joinSharedCalendarHint),
            onTap: () => go(
              () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const JoinCalendarPage(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  },
);
