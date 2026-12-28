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
        kIsWeb,
        kReleaseMode;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import 'api/api_client.dart';
import 'auth/auth_service.dart';
import 'build_config.dart';
import 'firebase_options.dart';
import 'links/invite_links.dart';
import 'prefs/app_prefs.dart';
import 'push/push_service.dart';
import 'shell/app_shell.dart';
import 'telemetry/firebase_telemetry.dart';
import 'telemetry/telemetry.dart';
import 'theme/syncroom.dart';

/// --dart-define=AUTH_EMULATOR=10.0.2.2:9099 to sign in against the local Auth emulator.
const _authEmulator = String.fromEnvironment('AUTH_EMULATOR');

Future<void> main() => runConfiguredApp(start: _startServices);

/// Validate before the callback can initialize Firebase, auth, links or push.
Future<void> runConfiguredApp({
  required Future<void> Function() start,
  bool releaseMode = kReleaseMode,
  String apiOrigin = apiBase,
  String invitationOrigin = inviteBase,
  String authEmulator = _authEmulator,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  if ((androidBeta &&
          (kIsWeb ||
              defaultTargetPlatform != TargetPlatform.android ||
              !DefaultFirebaseOptions.matchesBeta(
                DefaultFirebaseOptions.currentPlatform,
              ))) ||
      !isBuildConfigurationValid(
        releaseMode: releaseMode,
        apiOrigin: apiOrigin,
        invitationOrigin: invitationOrigin,
        authEmulator: authEmulator,
      )) {
    runApp(const _BuildConfigurationErrorApp());
    return;
  }
  await start();
}

class _BuildConfigurationErrorApp extends StatelessWidget {
  const _BuildConfigurationErrorApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Watch Party',
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('This build needs configuration'),
                SizedBox(height: 16),
                Text(
                  androidBeta
                      ? 'Ask the app provider for a corrected Android beta build.'
                      : 'Ask the app provider for a corrected build. Release builds '
                            'require HTTPS API_BASE and INVITE_BASE origins, with '
                            'AUTH_EMULATOR unset.',
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _startServices() async {
  LicenseRegistry.addLicense(_fontLicenses);
  final firebase = await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  if (androidBeta && !DefaultFirebaseOptions.matchesBeta(firebase.options)) {
    runApp(const _BuildConfigurationErrorApp());
    return;
  }
  if (_authEmulator.isNotEmpty) {
    final [host, port] = _authEmulator.split(':');
    await FirebaseAuth.instance.useAuthEmulator(host, int.parse(port));
  }
  final auth = AuthService();
  final prefs = await AppPrefs.load();
  await prefs.bindAccount(auth.user?.uid);
  final telemetry =
      supportsTelemetry(
        platform: defaultTargetPlatform,
        web: kIsWeb,
        release: kReleaseMode,
        emulator: _authEmulator.isNotEmpty,
      )
      ? firebaseTelemetry()
      : null;
  if (telemetry != null) {
    installErrorReporting(telemetry.report);
    unawaited(telemetry.restore());
  }
  final api = ApiClient(token: auth.idToken, telemetry: telemetry);
  final links = InviteLinks.fromPlatform();
  final push = _pushSupported
      ? PushService(api: api, messaging: FirebasePushMessaging(), links: links)
      : null;
  auth.changes.listen((u) {
    unawaited(prefs.bindAccount(u?.uid));
    unawaited(push?.onAuthChanged(u?.uid));
  });
  unawaited(push?.start());
  auth.beforeSignOut = () async {
    // Clear private history and retries while the token can still remove push.
    await Future.wait([
      prefs.bindAccount(null),
      if (push != null) push.unregister(),
    ]);
  };
  runApp(
    TelemetryScope(
      notifier: telemetry,
      child: WatchPartyApp(
        auth: auth,
        api: api,
        prefs: prefs,
        inviteLinks: links,
        push: push,
      ),
    ),
  );
}

/// The isolated Worker has no push sender. Skip token registration and prompts.
bool get _pushSupported =>
    !androidBeta &&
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
        debugShowCheckedModeBanner: false,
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
