import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/prefs/pending_creation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final origin = Uri.parse('https://rooms.example');
  const settings = ('Watch party', 'youtube', true, true);

  Future<PendingCreation> load({DateTime Function()? now}) async =>
      PendingCreation(await SharedPreferences.getInstance(), now: now);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'reloading for the same account preserves only the retry intent',
    () async {
      final first = await load();
      await first.bindAccount('alice');
      final key = await first.begin(origin, settings);
      final next = await load();
      await next.bindAccount('alice');
      expect(next.restore(origin)?.settings, settings);
      expect(await next.begin(origin, settings), key);
      final store = await SharedPreferences.getInstance();
      final record = jsonDecode(store.getString(PendingCreation.storageKey)!);
      expect(record.keys.toSet(), {
        'version',
        'account',
        'origin',
        'settings',
        'created',
        'key',
      });
      await next.clear(key: key);
      expect(store.containsKey(PendingCreation.storageKey), isFalse);
      expect(await next.begin(origin, settings), isNot(key));
    },
  );

  test(
    'settings, origin, account and sign-out invalidate the prior intent',
    () async {
      final pending = await load();
      await pending.bindAccount('alice');
      final key = await pending.begin(origin, settings);
      final edited = await pending.begin(origin, (
        'Other',
        'youtube',
        true,
        true,
      ));
      expect(edited, isNot(key));
      final moved = await pending.begin(
        Uri.parse('https://other.example'),
        settings,
      );
      expect(moved, isNot(edited));
      final generation = pending.generation;
      await pending.bindAccount('bob');
      expect(pending.isCurrent(generation, moved), isFalse);
      final bob = await pending.begin(origin, settings);
      expect(bob, isNot(moved));
      await pending.bindAccount(null);
      await pending.bindAccount('bob');
      expect(await pending.begin(origin, settings), isNot(bob));
    },
  );

  test('a request started before expiry can finish after it', () async {
    var now = DateTime.utc(2026, 12, 17);
    final pending = await load(now: () => now);
    await pending.bindAccount('alice');
    final key = await pending.begin(origin, settings);
    now = now.add(PendingCreation.lifetime - const Duration(seconds: 1));
    expect(await pending.begin(origin, settings), key);
    now = now.add(const Duration(seconds: 2));
    expect(pending.restore(origin), isNull);
    expect(pending.isCurrent(pending.generation, key), isTrue);
    await pending.clear(key: key);
    final store = await SharedPreferences.getInstance();
    expect(store.containsKey(PendingCreation.storageKey), isFalse);
  });

  test('expired and future records cannot recover a room', () async {
    var now = DateTime.utc(2026, 12, 17);
    final pending = await load(now: () => now);
    await pending.bindAccount('alice');
    final first = await pending.begin(origin, settings);
    now = now.add(PendingCreation.lifetime);
    final expired = await pending.begin(origin, settings);
    expect(expired, isNot(first));
    now = now.subtract(const Duration(seconds: 1));
    expect(await pending.begin(origin, settings), isNot(expired));
  });

  test(
    'corrupted records are discarded without failing room creation',
    () async {
      for (final corrupt in <Object>[
        '{',
        '[]',
        '{}',
        42,
        jsonEncode({'version': 1, 'key': 'bad'}),
      ]) {
        SharedPreferences.setMockInitialValues({
          PendingCreation.storageKey: corrupt,
        });
        final pending = await load();
        await pending.bindAccount('alice');
        expect(
          await pending.begin(origin, settings),
          matches(RegExp(r'^[A-Za-z0-9_-]{32}$')),
        );
      }
    },
  );

  test('a stale completion cannot clear a newer intent', () async {
    final pending = await load();
    await pending.bindAccount('alice');
    final old = await pending.begin(origin, settings);
    final next = await pending.begin(origin, ('New', 'netflix', false, true));
    await pending.clear(key: old);
    expect(pending.isCurrent(pending.generation, next), isTrue);
  });

  test('restore rejects malformed settings and unknown services', () async {
    for (final values in <Object>[
      ['Film', 'missing', true, true],
      ['Film', 'netflix', 'false', true],
      ['Film', 'netflix', true],
      ['', 'youtube', true, true],
      [' Film ', 'youtube', true, true],
      ['Film\nnight', 'youtube', true, true],
      [List.filled(513, 'x').join(), 'youtube', true, true],
      {'title': 'Film'},
    ]) {
      SharedPreferences.setMockInitialValues({
        PendingCreation.storageKey: jsonEncode({
          'version': 1,
          'account': 'alice',
          'origin': origin.origin,
          'created': DateTime.now().millisecondsSinceEpoch,
          'key': PendingCreation.newKey(),
          'settings': values,
        }),
      });
      final pending = await load();
      await pending.bindAccount('alice');
      expect(pending.restore(origin), isNull, reason: '$values');
    }
  });
}
