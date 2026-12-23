import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart'
    show
        LicenseEntry,
        LicenseEntryWithLineBreaks,
        LicenseRegistry,
        TargetPlatform,
        defaultTargetPlatform,
        kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import 'api/api_client.dart';
import 'auth/auth_service.dart';
import 'firebase_options.dart';
import 'links/invite_links.dart';
import 'prefs/app_prefs.dart';
import 'push/push_service.dart';
import 'shell/app_shell.dart';
import 'theme/syncroom.dart';

/// --dart-define=AUTH_EMULATOR=10.0.2.2:9099 to sign in against the local Auth emulator.
const _authEmulator = String.fromEnvironment('AUTH_EMULATOR');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(_fontLicenses);
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  if (_authEmulator.isNotEmpty) {
    final [host, port] = _authEmulator.split(':');
    await FirebaseAuth.instance.useAuthEmulator(host, int.parse(port));
  }
  final auth = AuthService();
  final prefs = await AppPrefs.load();
  await prefs.pendingCreation.bindAccount(auth.user?.uid);
  final api = ApiClient(token: auth.idToken);
  final links = InviteLinks.fromPlatform();
  final push = _pushSupported
      ? PushService(api: api, messaging: FirebasePushMessaging(), links: links)
      : null;
  auth.changes.listen((u) {
    unawaited(prefs.pendingCreation.bindAccount(u?.uid));
    unawaited(push?.onAuthChanged(u?.uid));
  });
  unawaited(push?.start());
  auth.beforeSignOut = () async {
    // Invalidate local retries while the current token can still remove push.
    await Future.wait([
      prefs.pendingCreation.bindAccount(null),
      if (push != null) push.unregister(),
    ]);
  };
  runApp(
    WatchPartyApp(
      auth: auth,
      api: api,
      prefs: prefs,
      inviteLinks: links,
      push: push,
    ),
  );
}

/// FCM push: Android now; iOS compiles but needs APNs set up to get a token.
bool get _pushSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// The SyncRoom fonts ship under the SIL Open Font License.
Stream<LicenseEntry> _fontLicenses() async* {
  for (final font in ['spacegrotesk', 'nunitosans', 'robotomono']) {
    final text = await rootBundle.loadString('assets/fonts/OFL-$font.txt');
    yield LicenseEntryWithLineBreaks([font], text);
  }
}

class WatchPartyApp extends StatelessWidget {
  const WatchPartyApp({
    super.key,
    required this.auth,
    required this.api,
    required this.prefs,
    this.inviteLinks,
    this.push,
  });
  final AuthService auth;
  final ApiClient api;
  final AppPrefs prefs;
  final InviteLinks? inviteLinks;
  final PushService? push;

  @override
  Widget build(BuildContext context) {
    final app = PrefsScope(
      prefs: prefs,
      child: MaterialApp(
        title: 'Watch Party',
        navigatorObservers: [
          if (inviteLinks case final links?) links.navigatorObserver,
        ],
        // SyncRoom is dark across all screens; the light theme is kept ready.
        theme: SyncRoom.light(),
        darkTheme: SyncRoom.dark(),
        themeMode: ThemeMode.dark,
        home: AppShell(
          auth: auth,
          api: api,
          inviteLinks: inviteLinks,
          pushMessages: push?.foreground,
        ),
      ),
    );
    final p = push;
    return p == null ? app : PushScope(push: p, child: app);
  }
}
