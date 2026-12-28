import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/links/netflix_shares.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('app.watchparty/netflix_share');
  const id = '1d26a56b-b66f-42a0-86d5-f58826210bb9';
  const another = '6e4df78b-d9c2-4701-8f68-0349c841c99c';
  const now = 1781210900000;
  Map<String, Object> draft({
    String ref = '123456',
    String uuid = id,
    int age = 0,
  }) => {'ref': ref, 'id': uuid, 'createdAt': now - age};

  late AppPrefs prefs;
  late SharedPreferences storage;
  late NetflixShares inbox;
  late List<MethodCall> calls;
  Object? response;
  Future<void> changed() => messenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(const MethodCall('changed')),
    (_) {},
  );

  Future<void> start(
    WidgetTester tester, {
    String? account = 'private-user',
  }) async {
    prefs = await testPrefs();
    storage = await SharedPreferences.getInstance();
    await prefs.bindAccount(account);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'take' ? response : null;
    });
    inbox = NetflixShares(prefs, storage, nowMs: () => now);
    addTearDown(() {
      inbox.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await tester.pump();
  }

  testWidgets(
    'cold launch uses an opaque stable scope, consumes once, persists no title',
    (tester) async {
      response = draft();
      await start(tester);
      expect(calls.map((c) => c.method), ['setScope', 'take']);
      final token = calls.first.arguments;
      expect(token, matches(RegExp('^[0-9a-f]{32}\$')));
      expect(calls.last.arguments, token);
      final link = inbox.pending!;
      expect(link.ref, '123456');
      expect(inbox.consume(link), isTrue);
      expect(inbox.consume(link), isFalse);
      await changed();
      await tester.pump();
      expect(inbox.pending, isNull);
      expect(
        storage.getKeys().map(storage.get).join(),
        isNot(contains('123456')),
      );
      inbox.dispose();
      response = null;
      inbox = NetflixShares(prefs, storage, nowMs: () => now);
      await tester.pump();
      expect(calls.last.arguments, token);
    },
  );

  testWidgets(
    'signed out never reads, sign out clears, same-account sign in rotates',
    (tester) async {
      response = null;
      await start(tester, account: null);
      await changed();
      await tester.pump();
      expect(calls.single.method, 'setScope');
      expect(calls.single.arguments, isNull);
      response = draft();
      await prefs.bindAccount('one');
      await tester.pump();
      final first = calls.last.arguments;
      final old = inbox.pending!;
      await prefs.bindAccount(null);
      expect(inbox.pending, isNull);
      expect(calls.last.arguments, isNull);
      response = null;
      await prefs.bindAccount('one');
      await tester.pump();
      expect(calls.last.arguments, isNot(first));
      expect(inbox.consume(old), isFalse);
    },
  );

  testWidgets(
    'a stale take cannot survive an account round trip or block another scope',
    (tester) async {
      final read = Completer<Object?>();
      response = read.future;
      await start(tester);
      final token = calls.last.arguments;
      response = null;
      await prefs.bindAccount('two');
      await prefs.bindAccount('private-user');
      await tester.pump();
      expect(calls.last.arguments, isNot(token));
      read.complete(draft());
      await tester.pump();
      expect(inbox.pending, isNull);
    },
  );

  testWidgets(
    'resuming and warm changes drain safely, latest replaces stale review, expires',
    (tester) async {
      response = null;
      await start(tester);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      response = draft();
      await changed();
      await tester.pump();
      expect(calls, hasLength(2));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      final old = inbox.pending!;
      response = draft(ref: '54321', uuid: another, age: 599000);
      await changed();
      await tester.pump();
      expect(inbox.consume(old), isFalse);
      expect(inbox.pending?.ref, '54321');
      await tester.pump(const Duration(seconds: 1));
      expect(inbox.pending, isNull);
    },
  );

  testWidgets(
    'another share during a take is drained and a failed plugin is harmless',
    (tester) async {
      final read = Completer<Object?>();
      response = read.future;
      await start(tester);
      response = draft(ref: '54321', uuid: another);
      await changed();
      read.complete(draft());
      await tester.pump();
      expect(inbox.pending?.ref, '54321');
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'disabled'),
      );
      await changed();
      await tester.pump();
      expect(inbox.pending?.ref, '54321');
    },
  );

  testWidgets('a previous draft is unavailable until the new share resolves', (
    tester,
  ) async {
    response = draft();
    await start(tester);
    final old = inbox.pending!;
    final read = Completer<Object?>();
    response = read.future;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(inbox.pending, isNull);
    expect(inbox.consume(old), isFalse);
    read.complete(draft(ref: '98765', uuid: another));
    await tester.pump();
    expect(inbox.pending?.ref, '98765');
  });

  testWidgets('malformed, future, expired and extra data never reach review', (
    tester,
  ) async {
    response = null;
    await start(tester);
    for (final item in <Object>[
      'https://netflix.com/title/123456',
      draft(age: -1),
      draft(age: 600000),
      draft(ref: '1234'),
      draft(ref: '1234567890123'),
      draft(ref: '12345?x'),
      draft(uuid: 'bad'),
      {...draft(), 'raw': 'private'},
      {...draft(), 'createdAt': 'yesterday'},
    ]) {
      response = item;
      await changed();
      await tester.pump();
      expect(inbox.pending, isNull);
    }
  });
}
