import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'harness.dart';

/// Every Figma frame, built with sample data, for the smoke tests and the
/// screenshot script. Name -> builder.
Map<String, Future<Widget> Function()> figmaScreens() {
  final api = fakeApi({
    'GET /api/voice': {'enabled': true},
    'GET /api/friends': sampleFriends(),
  });
  Future<AppPrefs> prefs() async {
    final p = await testPrefs({
      'linked_apps': ['netflix', 'jiohotstar', 'prime'],
    });
    await p.rememberRoom('K7Q2MX', 'Friday Movie Night');
    await p.rememberRoom('P3ZD8A', 'Cricket & Chill');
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

  final party = PartyInfo(
    id: 'K7Q2MX',
    title: 'Friday Movie Night',
    hostUserId: 'u1',
  );

  Future<Widget> room(SyncHealth health) async {
    final p = await prefs();
    final s = FakeSession();
    const aarav = Member(id: 'u1', name: 'Aarav');
    const priya = Member(id: 'u2', name: 'Priya M.');
    const me = Member(id: 'u3', name: 'Kabir');
    final now = DateTime.now().millisecondsSinceEpoch;
    s.show(
      members: const [aarav, priya, me],
      me: me,
      host: 'u1',
      voice: const [
        VoicePeer(userId: 'u1', session: 's1', track: 't1'),
        VoicePeer(userId: 'u3', session: 's3', track: 't3'),
      ],
      state: PlaybackState(
        mediaId: 'dQw4w9WgXcQ',
        playing: true,
        position: 2538,
        refTime: now,
        rate: 1,
        version: 3,
      ),
      chat: [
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
      ],
    );
    final voice = VoiceService(api: api, session: s)..joined = true;
    return app(
      p,
      RoomView(
        title: 'Friday Movie Night',
        app: StreamingApp.youtube,
        session: s,
        player: const ColoredBox(color: Color(0xFF0C0E16)),
        health: ValueNotifier(health),
        voice: voice,
        chatOn: true,
        events: [RoomEvent(now - 10000, 'Rohan joined the room')],
        chatInput: TextEditingController(),
        videoInput: TextEditingController(),
        onSend: () {},
        onLoadVideo: () {},
        onResync: () {},
        onStats: () {},
        onInvite: () {},
        onPassRemote: () {},
      ),
    );
  }

  return {
    'home': () => shell(0),
    'friends': () => shell(1),
    'apps': () => shell(2),
    'create_room': () async =>
        app(await prefs(), CreatePartyScreen(api: api, userName: 'Kabir Rao')),
    'join_connect_app': () async => app(
      await prefs(),
      JoinPartyScreen(api: api, party: party, app: StreamingApp.appleTv),
    ),
    'join_ready': () async =>
        app(await prefs(), JoinPartyScreen(api: api, party: party)),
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
            theme: Theme.of(context),
            errorColor: Colors.red,
          ),
        ),
      );
    },
    'room_synced': () => room(SyncHealth.ok),
    'room_resyncing': () =>
        room(const SyncHealth(SyncPhase.syncing, drift: -2)),
    'room_retry': () => room(const SyncHealth(SyncPhase.stuck, drift: -2)),
    'room_back_in_sync': () =>
        room(const SyncHealth(SyncPhase.recovered, drift: 0.1)),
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
          'partyId': 'K7Q2MX',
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
          'partyId': 'P3ZD8A',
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
