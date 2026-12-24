import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

void main() {
  test('YouTube is always linked; others are linked on request', () async {
    final prefs = await testPrefs();
    expect(prefs.linkedApps, [StreamingApp.youtube]);
    await prefs.setLinked(StreamingApp.netflix, true);
    expect(prefs.isLinked(StreamingApp.netflix), isTrue);
    await prefs.setLinked(StreamingApp.youtube, false);
    expect(prefs.isLinked(StreamingApp.youtube), isTrue);

    final again = AppPrefs(await SharedPreferences.getInstance());
    expect(again.isLinked(StreamingApp.netflix), isTrue);
  });

  test('recent rooms: newest first, no duplicates, capped', () async {
    final prefs = await testPrefs();
    await prefs.bindAccount('alice');
    for (var i = 0; i < AppPrefs.maxRecent + 2; i++) {
      await prefs.rememberRoom('R$i', 'Room $i');
    }
    await prefs.rememberRoom('R5', 'Room five');
    final rooms = prefs.recentRooms;
    expect(rooms.length, AppPrefs.maxRecent);
    expect(rooms.first.code, 'R5');
    expect(rooms.first.title, 'Room five');
    expect(rooms.where((r) => r.code == 'R5').length, 1);

    final again = AppPrefs(await SharedPreferences.getInstance());
    await again.bindAccount('alice');
    expect(again.recentRooms.map((r) => r.code), rooms.map((r) => r.code));
  });

  test(
    'all recent rooms can share a cue without swapping their labels',
    () async {
      final prefs = await testPrefs();
      await prefs.bindAccount('alice');
      const codes = [
        'BBBBBBBB',
        'DDDDDDDD',
        'FFFFFFFF',
        'HHHHHHHH',
        'JJJJJJJJ',
        'LLLLLLLL',
        'NNNNNNNN',
        'PPPPPPPP',
      ];
      for (final code in codes) {
        await prefs.rememberRoom(code, 'Movie night');
      }
      Map<String, String> labels(AppPrefs value) => {
        for (final room in value.recentRooms)
          room.code: value.recentRoomLabel(room),
      };
      final before = labels(prefs);
      expect(before.values.toSet(), hasLength(AppPrefs.maxRecent));
      await prefs.rememberRoom(codes.first, 'Movie night');
      expect(labels(prefs), before);
      final again = AppPrefs(await SharedPreferences.getInstance());
      await again.bindAccount('alice');
      expect(labels(again), before);
      final stale = again.recentRooms.first;
      await again.forgetRoom(stale.code);
      expect(() => again.recentRoomLabel(stale), returnsNormally);
    },
  );

  test('join muted persists', () async {
    final prefs = await testPrefs();
    expect(prefs.joinMuted, isFalse);
    await prefs.setJoinMuted(true);
    expect(AppPrefs(await SharedPreferences.getInstance()).joinMuted, isTrue);
  });

  test('unknown app ids in storage are ignored', () async {
    final prefs = await testPrefs({
      'linked_apps': ['netflix', 'gone'],
    });
    expect(prefs.linkedApps.map((a) => a.id), ['netflix', 'youtube']);
  });
}
