import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/build_config.dart';
import 'package:watch_party/firebase_options.dart';
import 'package:watch_party/home/welcome_screen.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/main.dart' as entry;
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/shell/app_shell.dart';

import 'support/harness.dart';

const _beta = 'https://watch-party-beta.watchparty-f3678.workers.dev';
const _production = 'https://watch-party.watchparty-f3678.workers.dev';

class _Firebase extends Fake implements FirebaseAuth {}

class _Guest extends Fake implements User {
  @override
  String get uid => 'synthetic';
  @override
  bool get isAnonymous => true;
  @override
  String get displayName => 'Guest';
}

class _GuestAuth extends Fake implements AuthService {
  @override
  final user = _Guest();
  @override
  Stream<User?> get userChanges => const Stream.empty();
  @override
  final namingGuest = ValueNotifier(false);
}

void main() {
  for (final release in [false, true]) {
    for (final api in [true, false]) {
      test(
        'non-beta rejects beta ${api ? 'API' : 'invite'} host, release=$release',
        () {
          bool valid(String origin) => isBuildConfigurationValid(
            releaseMode: release,
            beta: false,
            apiOrigin: api ? origin : _production,
            invitationOrigin: api ? _production : origin,
            authEmulator: '',
          );

          final betaUrls = [
            _beta,
            _beta.toUpperCase(),
            '$_beta/',
            '$_beta.',
            '$_beta:8443',
            '${_beta.toUpperCase()}.:443/',
            _beta.replaceFirst('https:', 'http:'),
            '$_beta:8787/path?query',
          ];
          expect(betaUrls.where(valid), isEmpty);
          expect(valid('$_beta.example.org:8443/'), isTrue);
          expect(valid('https://custom.example.org.'), isTrue);
          expect(valid('http://10.0.2.2:8787'), !release);
        },
      );
    }
  }

  test(
    'beta rejects cross-environment configuration before starting services',
    () {
      bool valid({
        String api = _beta,
        String invites = _beta,
        String emulator = '',
        String google = '',
      }) => isBuildConfigurationValid(
        releaseMode: false,
        beta: true,
        apiOrigin: api,
        invitationOrigin: invites,
        authEmulator: emulator,
        googleServerClientId: google,
      );
      expect(valid(), isTrue);
      expect(valid(api: _production), isFalse);
      expect(valid(invites: _production), isFalse);
      expect(valid(api: '$_beta.invalid'), isFalse);
      expect(valid(invites: '$_beta/'), isFalse);
      expect(valid(emulator: 'localhost:9099'), isFalse);
      expect(valid(google: 'other.apps.googleusercontent.com'), isFalse);
    },
  );

  test(
    'beta refuses a native default app with any mismatched identity field',
    () {
      expect(
        DefaultFirebaseOptions.betaAndroid.projectId,
        'watch-party-beta-f3678',
      );
      final expected = DefaultFirebaseOptions.betaAndroid.copyWith(
        apiKey: 'synthetic-beta-sdk-key',
        appId: '1:123456789:android:synthetic',
        messagingSenderId: '123456789',
      );
      expect(
        DefaultFirebaseOptions.matchesBeta(expected, expected: expected),
        isTrue,
      );
      for (final mismatch in [
        expected.copyWith(projectId: 'watch-party-f3678'),
        expected.copyWith(appId: 'other-android-app'),
        expected.copyWith(messagingSenderId: 'another-project'),
        expected.copyWith(appId: ''),
        expected.copyWith(messagingSenderId: ''),
        expected.copyWith(apiKey: 'another-key'),
        expected.copyWith(apiKey: ''),
      ]) {
        expect(
          DefaultFirebaseOptions.matchesBeta(mismatch, expected: expected),
          isFalse,
        );
      }
      expect(
        DefaultFirebaseOptions.matchesBeta(
          expected.copyWith(apiKey: ''),
          expected: expected.copyWith(apiKey: ''),
        ),
        isFalse,
      );
    },
  );

  // Exercise the compiled beta entry point in a dedicated run with
  // --dart-define=WP_ANDROID_BETA=true and a synthetic WP_BETA_FIREBASE_API_KEY.
  if (!const bool.fromEnvironment('WP_ANDROID_BETA')) return;

  test(
    'beta shares only beta invites and uses the beta Worker for sockets',
    () async {
      expect(apiBase, _beta);
      expect(inviteBase, _beta);
      expect(inviteUri('ABCDEFGH').origin, _beta);
      expect(inviteCodeFrom(Uri.parse('$_production/j/ABCDEFGH')), isNull);
      final api = ApiClient(
        token: () async => null,
        httpClient: MockClient((request) async {
          expect(request.url.origin, _beta);
          return http.Response('{"ticket":"synthetic"}', 201);
        }),
      );
      final socket = await api.partySocketUri('ABCDEFGH');
      expect(socket.scheme, 'wss');
      expect(socket.host, Uri.parse(_beta).host);
    },
  );

  testWidgets('beta binds only its Android Firebase project and explicit key', (
    tester,
  ) async {
    final options = DefaultFirebaseOptions.currentPlatform;
    expect(options.projectId, 'watch-party-beta-f3678');
    expect(
      options.apiKey ==
          const String.fromEnvironment('WP_BETA_FIREBASE_API_KEY'),
      isTrue,
    );
    expect(options.appId, '1:330479406942:android:ffdd9eb90c5537cbd9c9cf');
    expect(options.messagingSenderId, '330479406942');
  });

  testWidgets('beta configuration gates the startup callback even in debug', (
    tester,
  ) async {
    var starts = 0;
    Future<void> start() async {
      starts++;
    }

    for (final release in [false, true]) {
      await entry.runConfiguredApp(
        start: start,
        releaseMode: release,
        apiOrigin: _production,
      );
      await entry.runConfiguredApp(
        start: start,
        releaseMode: release,
        invitationOrigin: _production,
      );
      await entry.runConfiguredApp(
        start: start,
        releaseMode: release,
        authEmulator: 'localhost:9099',
      );
    }
    await tester.pump();
    expect(starts, 0);
    expect(find.text('This build needs configuration'), findsOneWidget);
    expect(find.textContaining('synthetic'), findsNothing);
  });

  testWidgets(
    'only configured Android beta starts services',
    (tester) async {
      var starts = 0;
      for (final release in [false, true]) {
        await entry.runConfiguredApp(
          start: () async {
            starts++;
          },
          releaseMode: release,
        );
      }
      final configured =
          defaultTargetPlatform == TargetPlatform.android &&
          const String.fromEnvironment('WP_BETA_FIREBASE_API_KEY')
              .trim()
              .isNotEmpty &&
          const String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID').isEmpty;
      expect(starts, configured ? 2 : 0);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'guest entry is available without invoking Google or advertising linking',
    (tester) async {
      final auth = AuthService(auth: _Firebase());
      await expectLater(
        auth.signInWithGoogle(),
        throwsA(
          isA<UnsupportedError>().having(
            (e) => e.message,
            'beta guidance',
            contains('guest'),
          ),
        ),
      );
      final prefs = await testPrefs();
      final api = fakeApi();
      await tester.pumpWidget(app(prefs, WelcomeScreen(auth: auth, api: api)));
      expect(find.text('Continue with Google'), findsNothing);
      expect(find.text('Continue as guest'), findsOneWidget);
      expect(
        find.textContaining('Continue as a guest in this beta'),
        findsOneWidget,
      );
      final guest = _GuestAuth();
      await tester.pumpWidget(app(prefs, AppShell(auth: guest, api: api)));
      await tester.pumpAndSettle();
      expect(find.text('Link Google'), findsNothing);
      await tester.pumpWidget(app(prefs, ProfileScreen(auth: guest, api: api)));
      await tester.pumpAndSettle();
      expect(find.textContaining('Link Google'), findsNothing);
      await tester.scrollUntilVisible(find.text('Automatic sync'), 250);
      await tester.pumpAndSettle();
      expect(find.text('Notification settings'), findsNothing);
      expect(find.textContaining('Use a room link or code'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
