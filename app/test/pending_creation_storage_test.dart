import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'failed preference writes do not hide a created room or block logout cleanup',
    (tester) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      const channel = MethodChannel('plugins.flutter.io/shared_preferences');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getAll') return <String, Object>{};
            throw PlatformException(code: 'unavailable');
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      SharedPreferences.resetStatic();
      final prefs = await AppPrefs.load();
      await prefs.pendingCreation.bindAccount('alice');
      final api = ApiClient(
        token: () async => 'token',
        httpClient: MockClient(
          (request) async => http.Response(
            '{"id":"ABCDEFGH","title":"Test","hostUserId":"alice"}',
            201,
          ),
        ),
      );
      await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsOneWidget);
      final key = await prefs.pendingCreation.begin(api.base, (
        'Watch party',
        'youtube',
        true,
        true,
      ));
      final generation = prefs.pendingCreation.generation;
      await prefs.pendingCreation.bindAccount(null);
      expect(prefs.pendingCreation.account, isNull);
      expect(prefs.pendingCreation.isCurrent(generation, key), isFalse);
      await prefs.pendingCreation.bindAccount('alice');
      expect(
        await prefs.pendingCreation.begin(api.base, (
          'Watch party',
          'youtube',
          true,
          true,
        )),
        isNot(key),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
