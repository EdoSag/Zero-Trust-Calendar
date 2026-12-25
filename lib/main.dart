import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:zero_trust_core/zero_trust_core.dart';

import 'data/shared_calendars.dart';
import 'app/app_gate.dart';
import 'app/calendar_config.dart';
import 'l10n/l10n.dart';
import 'ui/shared_calendar_pages.dart' show calendarSharingScope;

/// The core's start: the language picked in Settings (so the first frame
/// is already in it), the account server, and the links in account emails
/// before the first screen.
Future<void> main() => ztRunApp(
  config: calendarAppConfig,
  beforeStart: () => dotenv.load(fileName: '.env'),
  server: () => ZtServer.fromEnv(dotenv.env),
  overrides: [
    // Only admins rename or recolour a shared calendar for everyone.
    ztSpacePolicyProvider.overrideWithValue(calendarSpacePolicy),
  ],
  app: const ZeroTrustCalendarApp(),
);

class ZeroTrustCalendarApp extends StatelessWidget {
  const ZeroTrustCalendarApp({super.key, this.home = const AppGate()});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    return ZtAppFrame(
      // On-device task switcher label; the store name is Zero-Trust Calendar.
      title: 'ZT Calendar',
      localizationsDelegates: const [AppL10n.delegate],
      // Calendar's words ("Admin", "Leave calendar") on the shared sharing
      // screens.
      builder: (context, child) => calendarSharingScope(child!),
      home: home,
    );
  }
}
