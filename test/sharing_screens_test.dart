import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_trust_core/zero_trust_core.dart';
import 'package:zerotrust_calendar/caldav/caldav_bridge.dart';
import 'package:zerotrust_calendar/data/shared_calendars.dart';
import 'package:zerotrust_calendar/ui/calendars_page.dart';
import 'package:zerotrust_calendar/ui/desktop_bridge_page.dart';
import 'package:zerotrust_calendar/ui/find_a_time_page.dart';
import 'package:zerotrust_calendar/model/calendar_event.dart';
import 'package:zerotrust_calendar/ui/shared_calendar_pages.dart';
import 'package:zt_qr_scan/zt_qr_scan.dart';
import 'package:zt_sharing_ui/zt_sharing_ui.dart' show ztPendingJoinsProvider;

import 'home_page_test.dart' show app, expectTappableOnScreen, usePhoneScreen;

const _creds = BridgeCredentials(
  username: 'zt',
  password: 'abcd-efgh-jkmn-pqrs-tuvw',
  certPem: '',
  keyPem: '',
  fingerprint: 'AB:CD',
);

class _RunningBridge extends DesktopBridgeController {
  @override
  DesktopBridgeState build() => const DesktopBridgeState(
    enabled: true,
    running: true,
    address: '192.168.1.20',
    credentials: _creds,
  );

  @override
  Future<void> refreshAddress() async {}
}

/// A camera view with no camera: the test reads the codes itself.
class _Camera implements ZtScanCamera {
  ZtScanViewRequest? request;

  Widget build(BuildContext context, ZtScanViewRequest r) {
    request = r;
    return const ColoredBox(key: Key('fake-camera'), color: Colors.black);
  }

  void read(String text) => request!.onCode(ZtScannedCode(text));

  @override
  Future<void> pause() async {}

  @override
  Future<bool> hasLight() async => false;

  @override
  Future<void> toggleLight() async {}
}

Widget sharingApp(Widget home, {Locale? locale}) => app(
  home,
  const [],
  locale: locale,
  overrides: [
    sharedCalendarsProvider.overrideWith((ref) async => const []),
    ztPendingJoinsProvider.overrideWith((ref) async => const <PendingJoin>[]),
    desktopBridgeProvider.overrideWith(_RunningBridge.new),
  ],
);

void main() {
  for (final locale in const [Locale('en'), Locale('he')]) {
    testWidgets('join page: link, name and Join fit the screen ($locale)', (
      tester,
    ) async {
      usePhoneScreen(tester);
      await tester.pumpWidget(
        sharingApp(const JoinCalendarPage(), locale: locale),
      );
      await tester.pumpAndSettle();
      expectTappableOnScreen(
        tester,
        locale.languageCode == 'he' ? 'הצטרפות' : 'Join',
      );
      final fields = find.byType(TextFormField);
      expect(fields, findsNWidgets(2));
      // The name field sits under the link field, not on top of it.
      expect(
        tester.getRect(fields.at(1)).top,
        greaterThanOrEqualTo(tester.getRect(fields.at(0)).bottom),
      );
      // Bad link: the error shows instead of joining.
      await tester.enterText(fields.at(0), 'https://example.com');
      await tester.enterText(fields.at(1), 'Dana');
      await tester.tap(
        find.text(locale.languageCode == 'he' ? 'הצטרפות' : 'Join'),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          locale.languageCode == 'he'
              ? 'זה לא קישור הזמנה של Zero-Trust.'
              : "That isn't a Zero-Trust invite link.",
        ),
        findsOneWidget,
      );
    });
  }

  test('a scanned code that is no invite link is refused', () {
    expect(
      () => readInviteCode(const ZtScannedCode('https://example.com')),
      throwsFormatException,
    );
  });

  testWidgets('join page: the QR scan keeps scanning a wrong code, in '
      'Calendar\'s words, and fills in an invite', (tester) async {
    usePhoneScreen(tester);
    final camera = _Camera();
    await tester.pumpWidget(
      sharingApp(JoinCalendarPage(scanView: camera.build)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Join a shared calendar'), findsOneWidget);
    await tester.tap(find.byTooltip('Scan QR code'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fake-camera')), findsOneWidget);
    camera.read('https://example.com');
    await tester.pump();
    expect(find.text("That isn't a Zero-Trust invite link."), findsOneWidget);
    expect(find.byKey(const Key('fake-camera')), findsOneWidget);
  });

  testWidgets('the + on Calendars offers new, shared, family and join', (
    tester,
  ) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(sharingApp(const CalendarsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    final labels = [
      'New calendar',
      'New shared calendar',
      'New family calendar',
      'Join a shared calendar',
    ];
    double? last;
    for (final label in labels) {
      final tile = find.ancestor(
        of: find.text(label).last,
        matching: find.byType(ListTile),
      );
      expect(tile, findsOneWidget, reason: label);
      final rect = tester.getRect(tile);
      if (last != null) expect(rect.top, greaterThanOrEqualTo(last));
      last = rect.bottom;
      expect(tile.hitTestable(), findsOneWidget, reason: label);
    }
  });

  for (final locale in const [Locale('en'), Locale('he')]) {
    testWidgets('desktop bridge shows address, login and copy buttons '
        '($locale)', (tester) async {
      usePhoneScreen(tester);
      await tester.pumpWidget(
        sharingApp(const DesktopBridgePage(), locale: locale),
      );
      await tester.pumpAndSettle();
      expect(find.text('https://192.168.1.20:8443/'), findsOneWidget);
      expect(find.text('abcd-efgh-jkmn-pqrs-tuvw'), findsOneWidget);
      final copies = find.byIcon(Icons.copy);
      expect(copies, findsNWidgets(3));
      final width =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      for (var i = 0; i < 3; i++) {
        final r = tester.getRect(copies.at(i));
        // Copy buttons sit at the row's end: right in English, left in Hebrew.
        if (locale.languageCode == 'he') {
          expect(r.center.dx, lessThan(width / 2));
        } else {
          expect(r.center.dx, greaterThan(width / 2));
        }
      }
      // The password stays left-to-right inside Hebrew.
      final pw = tester.widget<Text>(find.text('abcd-efgh-jkmn-pqrs-tuvw'));
      expect(pw.textDirection, TextDirection.ltr);
    });
  }

  for (final locale in const [Locale('en'), Locale('he')]) {
    testWidgets('find a time lists free slots as chips ($locale)', (
      tester,
    ) async {
      usePhoneScreen(tester);
      const info = SpaceInfo(
        id: 's1',
        app: 'calendar',
        keyEpoch: 1,
        myRole: SpaceRole.admin,
      );
      await tester.pumpWidget(
        app(
          const FindATimePage(spaceId: 's1'),
          const [],
          locale: locale,
          overrides: [
            sharedCalendarsProvider.overrideWith(
              (ref) async => [
                SharedCalendar(
                  entry: const SpaceEntry(info: info),
                  info: const ZtCalendarInfo(
                    id: 'shared:s1',
                    name: 'Family',
                    color: 1,
                  ),
                  events: const [],
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      final chips = find.byType(ActionChip);
      expect(chips, findsWidgets);
      final first = tester.getRect(chips.first);
      final width =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      // First slot starts the row: left in English, right in Hebrew.
      if (locale.languageCode == 'he') {
        expect(first.center.dx, greaterThan(width / 2));
      } else {
        expect(first.center.dx, lessThan(width / 2));
      }
      expect(chips.first.hitTestable(), findsOneWidget);
      await tester.tap(find.byType(FilterChip).first);
      await tester.pumpAndSettle();
    });
  }

  for (final local in const [false, true]) {
    testWidgets('"New calendar" offers sharing only with an account (local: $local)', (
      tester,
    ) async {
      usePhoneScreen(tester);
      await tester.pumpWidget(
        app(
          const CalendarsPage(),
          const [],
          overrides: [
            sharedCalendarsProvider.overrideWith((ref) async => const []),
            ztLocalVaultOpenProvider.overrideWithValue(local),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      if (local) {
        // Kept on this device only: straight to the new calendar.
        expect(find.text('New shared calendar'), findsNothing);
        expect(find.byType(TextField), findsWidgets);
      } else {
        expect(find.text('New shared calendar'), findsOneWidget);
      }
    });
  }
}
