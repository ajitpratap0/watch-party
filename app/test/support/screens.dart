import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/files/local_video.dart';
import 'package:watch_party/home/welcome_screen.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'files.dart';
import 'harness.dart';

class _SignedOut extends Fake implements AuthService {}

/// Every Figma frame, built with sample data, for the smoke tests and the
/// screenshot script. Name -> builder.
Map<String, Future<Widget> Function()> figmaScreens() {
  final api = fakeApi({
    'GET /api/voice': {'enabled': true},
    'GET /api/friends': sampleFriends(),
  });
  Future<AppPrefs> prefs({String place = 'phone'}) async {
    final p = await testPrefs({
      'linked_apps': ['netflix', 'jiohotstar', 'prime'],
      'watch_place': place,
    });
    await p.rememberRoom('K7Q2MXAB', 'Friday Movie Night');
    await p.rememberRoom('P3ZD8ABC', 'Cricket & Chill');
    return p;
  }

  Future<Widget> shell(int tab) async => app(
    await prefs(),
    SignedInShell(
      userName: 'Kabir Rao',
      isGuest: false,
      api: api,
      onProfile: () {},
      initialTab: tab,
    ),
  );

  PartyInfo preview(String mediaId) => PartyInfo(
    id: 'K7Q2MXAB',
    title: 'Friday Movie Night',
    hostUserId: 'u1',
    mediaId: mediaId,
  );

  /// [companion]: a Netflix title in companion mode, with you as host,
  /// watched on [place].
  Future<Widget> room(
    SyncHealth health, {
    bool companion = false,
    String place = 'phone',
  }) async {
    final p = await prefs(place: place);
    final s = FakeSession();
    s.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    const aarav = Member(id: 'u1', name: 'Aarav');
    const priya = Member(id: 'u2', name: 'Priya M.');
    const me = Member(id: 'u3', name: 'Kabir');
    final now = DateTime.now().millisecondsSinceEpoch;
    s.show(
      members: const [aarav, priya, me],
      me: me,
      host: companion ? 'u3' : 'u1',
      voice: const [
        VoicePeer(
          conn: 'c1',
          userId: 'u1',
          sessionId: 's1',
          track: 'mic',
          muted: false,
        ),
        VoicePeer(
          conn: 'c3',
          userId: 'u3',
          sessionId: 's3',
          track: 'mic',
          muted: false,
        ),
      ],
      state: PlaybackState(
        mediaId: companion ? 'nf:80100172' : 'dQw4w9WgXcQ',
        mediaTitle: companion ? 'Night Shift · S1 E3' : null,
        playing: true,
        position: 2538,
        refTime: now,
        rate: 1,
        version: 3,
      ),
      chat: [
        if (companion)
          // The companion controls leave room for one complete message.
          // Use a fixed local time so the README image is reproducible.
          ChatMessage(
            id: 'c2',
            from: priya,
            text: 'Ready for the countdown!',
            at: DateTime(2026, 1, 1, 20, 15).millisecondsSinceEpoch,
          )
        else ...[
          ChatMessage(
            id: 'c1',
            from: aarav,
            text: 'Wait for this scene right at 42:20!! So good.',
            at: now - 60000,
          ),
          ChatMessage(
            id: 'c2',
            from: priya,
            text: 'Audio is super crisp on my end. Who has the remote?',
            at: now - 30000,
          ),
          ChatMessage(
            id: 'c3',
            from: me,
            text: 'Me. Popcorn first!',
            at: now - 20000,
          ),
        ],
      ],
    );
    if (companion) {
      s.positionReports
        ..['u1'] = PositionReport(from: 'u1', pos: 2542, at: now)
        ..['u2'] = PositionReport(from: 'u2', pos: 2538, at: now);
    }
    final voice = CloudflareVoice(api: api, code: 'K7Q2MXAB', announce: (_) {})
      ..status.value = VoiceStatus.live
      ..muted.value = place != 'phone';
    return app(
      p,
      RoomView(
        title: 'Friday Movie Night',
        app: companion ? StreamingApp.netflix : StreamingApp.youtube,
        session: s,
        player: const ColoredBox(color: Color(0xFF0C0E16)),
        health: ValueNotifier(health),
        voice: voice,
        events: [
          if (!companion) RoomEvent(now - 10000, 'Rohan joined the room'),
        ],
        chatInput: TextEditingController(),
        videoInput: TextEditingController(),
        onSend: () {},
        onLoadVideo: () {},
        onResync: () {},
        onStats: () {},
        onInvite: () {},
        onPeople: () {},
        onPassRemote: () {},
      ),
    );
  }

  /// Everyone plays their own copy of a video file.
  Future<Widget> fileRoom({required bool host, bool opened = false}) async {
    final s = FakeSession();
    s.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    const priya = Member(id: 'u2', name: 'Priya M.');
    const me = Member(id: 'u3', name: 'Kabir');
    final id = 'file:7634000-${host ? 'h' : 'g'}';
    if (opened) {
      OpenedVideos.remember(
        id,
        LocalVideo(
          uri: Uri.parse('content://sample'),
          name: 'Goa trip.mp4',
          length: const Duration(milliseconds: 7634000),
        ),
      );
    }
    s.show(
      members: const [me, priya],
      me: me,
      host: host ? 'u3' : 'u2',
      state: PlaybackState(
        mediaId: id,
        mediaTitle: 'Goa trip',
        playing: false,
        position: 2538,
        refTime: 0,
        rate: 1,
        version: 3,
      ),
    );
    return withFiles(
      app(
        await prefs(),
        RoomView(
          title: 'Friday Movie Night',
          app: StreamingApp.file,
          session: s,
          player: const SizedBox(),
          health: ValueNotifier(SyncHealth.ok),
          voice: CloudflareVoice(api: api, code: 'K7Q2MXAB', announce: (_) {}),
          events: const [],
          chatInput: TextEditingController(),
          videoInput: TextEditingController(),
          onSend: () {},
          onLoadVideo: () {},
          onResync: () {},
          onStats: () {},
          onInvite: () {},
          onPeople: () {},
          onPassRemote: () {},
        ),
      ),
      picker: FakePicker(file: pickedFile('Goa trip.mp4')),
      player: () =>
          FakeFilePlayer(length: const Duration(milliseconds: 7634000)),
    );
  }

  return {
    'welcome': () async =>
        app(await prefs(), WelcomeScreen(auth: _SignedOut(), api: api)),
    'home': () => shell(0),
    'friends': () => shell(1),
    'apps': () => shell(2),
    'create_room': () async =>
        app(await prefs(), CreatePartyScreen(api: api, userName: 'Kabir Rao')),
    'create_file_room': () async => withFiles(
      app(await prefs(), CreatePartyScreen(api: api, userName: 'Kabir Rao')),
      picker: FakePicker(file: pickedFile('Goa trip.mp4')),
      player: FakeFilePlayer.new,
    ),
    'join_connect_app': () async => app(
      await prefs(),
      JoinPartyScreen(api: api, party: preview('atv:movie')),
    ),
    'join_ready': () async => app(
      await prefs(),
      JoinPartyScreen(api: api, party: preview('dQw4w9WgXcQ')),
    ),
    'profile': () async {
      final p = await prefs();
      return app(
        p,
        Builder(
          builder: (context) => ProfileView(
            name: 'Kabir Rao',
            how: 'kabir@example.com',
            isGuest: false,
            prefs: p,
            onEdit: () {},
            onLinkGoogle: () {},
            onSignOut: () {},
            onBlocked: () {},
            onDelete: () {},
            theme: Theme.of(context),
            errorColor: Colors.red,
          ),
        ),
      );
    },
    'room_synced': () => room(const SyncHealth(SyncPhase.synced, drift: 0)),
    'room_resyncing': () =>
        room(const SyncHealth(SyncPhase.syncing, drift: -2)),
    'room_retry': () => room(const SyncHealth(SyncPhase.stuck, drift: -2)),
    'room_back_in_sync': () =>
        room(const SyncHealth(SyncPhase.recovered, drift: 0.1)),
    'room_companion': () => room(SyncHealth.ok, companion: true),
    'room_tv': () => room(SyncHealth.ok, companion: true, place: 'tv'),
    'room_file_open': () => fileRoom(host: false),
    'room_file': () => fileRoom(host: true, opened: true),
    'room_place': () => room(SyncHealth.ok, companion: true, place: ''),
  };
}

/// GET /api/friends sample: two friends live, one offline, one request each way.
Map<String, Object?> sampleFriends() {
  final now = DateTime.now().millisecondsSinceEpoch;
  return {
    'code': 'K7Q2MXA',
    'friends': [
      {
        'id': 'u1',
        'name': 'Aarav',
        'image': null,
        'presence': {
          'state': 'watching',
          'partyId': 'K7Q2MXAB',
          'partyTitle': 'Friday Movie Night',
          'since': now - 720000,
        },
      },
      {
        'id': 'u2',
        'name': 'Priya M.',
        'image': null,
        'presence': {
          'state': 'watching',
          'partyId': 'P3ZD8ABC',
          'partyTitle': 'Cricket & Chill with a very long room name',
          'since': now - 60000,
        },
      },
      {
        'id': 'u4',
        'name': 'Rohan',
        'image': null,
        'presence': {'state': 'offline', 'lastSeenAt': now - 3 * 3600000},
      },
    ],
    'incoming': [
      {'id': 'u5', 'name': 'Meera', 'image': null, 'createdAt': now},
    ],
    'outgoing': [
      {'id': 'u6', 'name': 'Dev', 'image': null, 'createdAt': now},
    ],
  };
}
