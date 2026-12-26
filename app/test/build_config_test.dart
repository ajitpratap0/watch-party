import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/build_config.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/main.dart' as app;

const _apiOrigin = 'https://api.example.test';
const _inviteOrigin = 'https://invites.example.test';

bool _valid({
  bool releaseMode = true,
  String apiOrigin = _apiOrigin,
  String invitationOrigin = _inviteOrigin,
  String authEmulator = '',
}) => isBuildConfigurationValid(
  releaseMode: releaseMode,
  apiOrigin: apiOrigin,
  invitationOrigin: invitationOrigin,
  authEmulator: authEmulator,
);

void main() {
  test('release accepts distinct HTTPS API and invitation origins', () {
    expect(_valid(), isTrue);
    expect(
      _valid(
        apiOrigin: 'https://api.example.test:8443/',
        invitationOrigin: 'https://invites.example.test/',
      ),
      isTrue,
    );
    expect(_valid(apiOrigin: 'https://[::1]:8443'), isTrue);
  });

  for (final invalid in <String>[
    '',
    'http://10.0.2.2:8787',
    'api.example.test',
    '//api.example.test',
    'https://',
    'https://[invalid',
    'https://api.example.test:invalid',
    'https://api.example.test:65536',
    'https://api.example.test:0',
    'https://name:password@api.example.test',
    'https://@api.example.test',
    'https://api.example.test/prefix',
    'https://api.example.test/prefix/..',
    'https://api.example.test//',
    'https://api.example.test?secret=value',
    'https://api.example.test?',
    'https://api.example.test#private',
    'https://api.example.test#',
    ' https://api.example.test',
    'https://api.example.test\n',
    'https://api .example.test',
    'https://api.example.test\\prefix',
  ]) {
    test('release rejects invalid API origin $invalid', () {
      expect(_valid(apiOrigin: invalid), isFalse);
    });
    test('release rejects invalid invitation origin $invalid', () {
      expect(_valid(invitationOrigin: invalid), isFalse);
    });
  }

  test('release rejects any nonempty auth emulator setting', () {
    expect(_valid(authEmulator: '127.0.0.1:9099'), isFalse);
    expect(_valid(authEmulator: ' '), isFalse);
  });

  test('development preserves emulator and local URL behavior', () {
    expect(
      _valid(
        releaseMode: false,
        apiOrigin: 'http://10.0.2.2:8787',
        invitationOrigin: 'http://localhost:8787',
        authEmulator: '10.0.2.2:9099',
      ),
      isTrue,
    );
  });

  testWidgets('invalid release never starts services or shows config values', (
    tester,
  ) async {
    var starts = 0;
    await app.runConfiguredApp(
      start: () async {
        starts++;
      },
      releaseMode: true,
      apiOrigin: 'http://private-api.example.test?token=private-token',
      invitationOrigin: _inviteOrigin,
      authEmulator: 'private-emulator:9099',
    );
    await tester.pump();

    expect(starts, 0);
    expect(find.text('This build needs configuration'), findsOneWidget);
    expect(find.textContaining('API_BASE'), findsOneWidget);
    expect(find.textContaining('INVITE_BASE'), findsOneWidget);
    expect(find.textContaining('AUTH_EMULATOR'), findsOneWidget);
    expect(find.textContaining('private-api'), findsNothing);
    expect(find.textContaining('private-token'), findsNothing);
    expect(find.textContaining('private-emulator'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('valid release starts services once', (tester) async {
    var starts = 0;
    await app.runConfiguredApp(
      start: () async {
        starts++;
      },
      releaseMode: true,
      apiOrigin: _apiOrigin,
      invitationOrigin: _inviteOrigin,
    );
    expect(starts, 1);
    expect(find.text('This build needs configuration'), findsNothing);
  });

  testWidgets('nonrelease starts services with existing configuration', (
    tester,
  ) async {
    var starts = 0;
    await app.runConfiguredApp(
      start: () async {
        starts++;
      },
      releaseMode: false,
      apiOrigin: apiBase,
      invitationOrigin: inviteBase,
      authEmulator: '10.0.2.2:9099',
    );
    expect(starts, 1);
    expect(find.text('This build needs configuration'), findsNothing);
  });
}
