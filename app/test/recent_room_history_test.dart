import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/prefs/app_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/shared_preferences');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<String, Object> disk;
  var historyMutations = 0;
  Completer<void>? started;
  Completer<bool>? heldWrite;

  setUp(() {
    disk = {};
    historyMutations = 0;
    started = null;
    heldWrite = null;
    SharedPreferences.resetStatic();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAll') return Map<String, Object>.of(disk);
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final key = args['key'] as String;
      if (key == 'flutter.recent_room_history') historyMutations++;
      if (call.method == 'remove') {
        disk.remove(key);
      } else {
        if (key == 'flutter.recent_room_history' && heldWrite != null) {
          final write = heldWrite!;
          heldWrite = null;
          started!.complete();
          await write.future;
        }
        disk[key] = args['value'] as Object;
      }
      return true;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<AppPrefs> reload() async {
    SharedPreferences.resetStatic();
    return AppPrefs.load();
  }

  test('forget removes only that local room and survives restart', () async {
    final prefs = await reload();
    await prefs.bindAccount('alice');
    await prefs.rememberRoom('ABCDEFGH', 'Movie night');
    await prefs.rememberRoom('K7Q2MXAB', 'Other room');
    await prefs.forgetRoom('ABCDEFGH');
    expect(prefs.recentRooms.map((r) => r.code), ['K7Q2MXAB']);
    final again = await reload();
    await again.bindAccount('alice');
    expect(again.recentRooms.map((r) => r.code), ['K7Q2MXAB']);
    await again.bindAccount('bob');
    expect(again.recentRooms, isEmpty);
  });

  test('a delayed remember cannot restore a forgotten local room', () async {
    final prefs = await reload();
    await prefs.bindAccount('alice');
    started = Completer<void>();
    final blocked = Completer<bool>();
    heldWrite = blocked;
    final remembering = prefs.rememberRoom('ABCDEFGH', 'Movie night');
    await started!.future;
    final forgetting = prefs.forgetRoom('ABCDEFGH');
    expect(prefs.recentRooms, isEmpty);
    blocked.complete(true);
    await Future.wait([remembering, forgetting]);
    final again = await reload();
    await again.bindAccount('alice');
    expect(again.recentRooms, isEmpty);
  });

  test(
    'legacy history is never assigned to the first signed-in account',
    () async {
      disk.addAll({
        'flutter.recent_room_codes': ['PRIVATE1'],
        'flutter.recent_room_titles': ['Private movie'],
        'flutter.linked_apps': ['netflix'],
        'flutter.join_muted': true,
      });
      final prefs = await reload();
      expect(prefs.recentRooms, isEmpty);
      await prefs.bindAccount('alice');
      expect(prefs.recentRooms, isEmpty);
      expect(disk.containsKey('flutter.recent_room_codes'), isFalse);
      expect(disk.containsKey('flutter.recent_room_titles'), isFalse);
      expect(disk.containsKey('flutter.recent_room_history'), isFalse);
      expect(prefs.joinMuted, isTrue);
      expect(prefs.isLinked(StreamingApp.netflix), isTrue);
    },
  );

  test(
    'same-account restart restores history only after account binding',
    () async {
      final prefs = await reload();
      await prefs.bindAccount('alice');
      await prefs.rememberRoom('ROOMA', 'Alice movie');
      final writesBeforeRestart = historyMutations;
      final again = await reload();
      expect(again.recentRooms, isEmpty);
      await again.bindAccount('alice');
      expect(again.recentRooms.single.code, 'ROOMA');
      expect(again.recentRooms.single.title, 'Alice movie');
      expect(historyMutations, writesBeforeRestart);
      final generation = again.accountGeneration;
      await again.bindAccount('alice');
      expect(again.accountGeneration, generation);
      expect(again.recentRooms.single.code, 'ROOMA');
    },
  );

  test(
    'switching accounts clears history and invalidates prior work',
    () async {
      final prefs = await reload();
      await prefs.bindAccount('alice');
      await prefs.rememberRoom('ROOMA', 'Alice movie');
      final generation = prefs.accountGeneration;
      final switching = prefs.bindAccount('bob');
      expect(prefs.recentRooms, isEmpty);
      expect(prefs.accountGeneration, isNot(generation));
      expect(prefs.pendingCreation.account, 'bob');
      await switching;
      await prefs.rememberRoom('ROOMB', 'Bob movie');
      final again = await reload();
      await again.bindAccount('bob');
      expect(again.recentRooms.map((r) => r.code), ['ROOMB']);
      await again.bindAccount('alice');
      expect(again.recentRooms, isEmpty);
    },
  );

  test(
    'sign-out immediately clears history and rejects later remembers',
    () async {
      final prefs = await reload();
      await prefs.bindAccount('alice');
      await prefs.rememberRoom('ROOMA', 'Alice movie');
      final generation = prefs.accountGeneration;
      final signingOut = prefs.bindAccount(null);
      expect(prefs.recentRooms, isEmpty);
      expect(prefs.accountGeneration, isNot(generation));
      expect(prefs.pendingCreation.account, isNull);
      await prefs.rememberRoom('LATE', 'Late response');
      await signingOut;
      final again = await reload();
      await again.bindAccount('alice');
      expect(again.recentRooms, isEmpty);
    },
  );

  test('a pending older write cannot restore signed-out history', () async {
    final prefs = await reload();
    await prefs.bindAccount('alice');
    started = Completer<void>();
    final blocked = Completer<bool>();
    heldWrite = blocked;
    final remembering = prefs.rememberRoom('ROOMA', 'Alice movie');
    await started!.future;
    final signingOut = prefs.bindAccount(null);
    expect(prefs.recentRooms, isEmpty);
    blocked.complete(true);
    await Future.wait([remembering, signingOut]);
    final again = await reload();
    await again.bindAccount('alice');
    expect(again.recentRooms, isEmpty);
  });

  test('a delayed write cannot replace the next account’s rooms', () async {
    final prefs = await reload();
    await prefs.bindAccount('alice');
    started = Completer<void>();
    final blocked = Completer<bool>();
    heldWrite = blocked;
    final first = prefs.rememberRoom('ABCDEFGH', 'Alice movie');
    await started!.future;
    final switchAccount = prefs.bindAccount('bob');
    final second = prefs.rememberRoom('K7Q2MXAB', 'Bob movie');
    expect(prefs.recentRooms.single.title, 'Bob movie');
    blocked.complete(true);
    await Future.wait([first, switchAccount, second]);
    final again = await reload();
    await again.bindAccount('bob');
    expect(again.recentRooms.single.code, 'K7Q2MXAB');
    expect(again.recentRooms.single.title, 'Bob movie');
  });

  test('a stalled history write cannot block sign-out indefinitely', () async {
    final prefs = await reload();
    await prefs.bindAccount('alice');
    started = Completer<void>();
    final blocked = Completer<bool>();
    heldWrite = blocked;
    final remembering = prefs.rememberRoom('ROOMA', 'Alice movie');
    await started!.future;
    final signingOut = prefs.bindAccount(null);
    expect(prefs.recentRooms, isEmpty);
    try {
      await signingOut.timeout(const Duration(seconds: 2));
    } finally {
      blocked.complete(true);
      await remembering;
    }
    await prefs.bindAccount('bob');
    final again = await reload();
    await again.bindAccount('alice');
    expect(again.recentRooms, isEmpty);
  });

  test(
    'concurrent remembers persist matching newest codes and titles',
    () async {
      final prefs = await reload();
      await prefs.bindAccount('alice');
      await Future.wait([
        prefs.rememberRoom('ROOMA', 'Alice first'),
        prefs.rememberRoom('ROOMB', 'Alice second'),
        prefs.rememberRoom('ROOMA', 'Alice latest'),
      ]);
      final again = await reload();
      await again.bindAccount('alice');
      expect(again.recentRooms.map((r) => (r.code, r.title)), [
        ('ROOMA', 'Alice latest'),
        ('ROOMB', 'Alice second'),
      ]);
    },
  );

  for (final value in [
    '{broken',
    jsonEncode({'version': 1, 'rooms': []}),
    jsonEncode({'version': 2, 'account': 'alice', 'rooms': []}),
    jsonEncode({
      'version': 1,
      'account': 'alice',
      'rooms': [
        {'code': 'SECRET', 'title': 42},
      ],
    }),
  ]) {
    test('malformed stored history is discarded: $value', () async {
      disk['flutter.recent_room_history'] = value;
      final prefs = await reload();
      await prefs.bindAccount('alice');
      expect(prefs.recentRooms, isEmpty);
    });
  }
}
