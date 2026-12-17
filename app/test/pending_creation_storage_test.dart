import 'dart:async';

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

  testWidgets('stalled persistence cannot block Invite or sign-out', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    const channel = MethodChannel('plugins.flutter.io/shared_preferences');
    final messenger = tester.binding.defaultBinaryMessenger;
    final writes = Completer<bool>();
    var stalled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAll') return <String, Object>{};
      if (stalled) return writes.future;
      return true;
    });
    addTearDown(() {
      if (!writes.isCompleted) writes.complete(false);
      messenger.setMockMethodCallHandler(channel, null);
    });
    SharedPreferences.resetStatic();
    final prefs = await AppPrefs.load();
    final pending = prefs.pendingCreation;
    await pending.bindAccount('alice');
    var posts = 0;
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((request) async {
        if (request.method != 'POST') return http.Response('{}', 404);
        posts++;
        return http.Response(
          '{"id":"ABCDEFGH","title":"Test","hostUserId":"alice"}',
          201,
        );
      }),
    );
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
    stalled = true;
    await tester.tap(find.text('Invite'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(posts, 1);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(InviteSheet), findsOneWidget);
    expect(pending.restore(api.base), isNull);

    stalled = false;
    await pending.begin(api.base, ('Another room', 'youtube', true, true));
    stalled = true;
    var signedOut = false;
    final cleanup = pending.bindAccount(null).then((_) => signedOut = true);
    expect(pending.account, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(signedOut, isTrue);
    await cleanup;
    writes.complete(true);
    await tester.pump();
    expect(pending.restore(api.base), isNull);
    expect(posts, 1);
  });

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
