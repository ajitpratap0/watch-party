import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

class _Mounts {
  int mounted = 0;
  int disposed = 0;
}

class _Player extends StatefulWidget {
  const _Player(this.counts);
  final _Mounts counts;
  @override
  State<_Player> createState() => _PlayerState();
}

class _PlayerState extends State<_Player> {
  @override
  void initState() {
    super.initState();
    widget.counts.mounted++;
  }

  @override
  void dispose() {
    widget.counts.disposed++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Text('Native player');
}

void main() {
  testWidgets('player survives first host welcome and reconnect', (
    tester,
  ) async {
    final counts = _Mounts();
    final session = FakeSession();
    final chat = TextEditingController();
    final video = TextEditingController();
    final health = ValueNotifier(SyncHealth.ok);
    addTearDown(session.dispose);
    addTearDown(chat.dispose);
    addTearDown(video.dispose);
    addTearDown(health.dispose);
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        RoomView(
          title: 'Movie',
          app: StreamingApp.youtube,
          session: session,
          player: _Player(counts),
          health: health,
          voice: null,
          events: const [],
          chatInput: chat,
          videoInput: video,
          onSend: () {},
          onLoadVideo: () {},
          onResync: () {},
          onStats: () {},
          onInvite: () {},
          onPassRemote: () {},
        ),
      ),
    );
    expect(counts.mounted, 1);
    for (final size in [phone.flipped, phone]) {
      tester.view.physicalSize = size * 3;
      await tester.pump();
      expect(counts.mounted, 1);
      expect(counts.disposed, 0);
    }
    const me = Member(id: 'me', name: 'Tester');
    for (final status in [
      ConnectionStatus.connected,
      ConnectionStatus.reconnecting,
      ConnectionStatus.connected,
    ]) {
      session.show(members: const [me], me: me, host: 'me', status: status);
      await tester.pump();
      expect(counts.mounted, 1);
      expect(counts.disposed, 0);
    }
    await tester.pumpWidget(const SizedBox());
    expect(counts.disposed, 1);
  });

  testWidgets(
    'companion-only room creates no player and later keeps one across switches',
    (tester) async {
      final counts = _Mounts();
      final session = FakeSession();
      final chat = TextEditingController();
      final video = TextEditingController();
      final health = ValueNotifier(SyncHealth.ok);
      addTearDown(session.dispose);
      addTearDown(chat.dispose);
      addTearDown(video.dispose);
      addTearDown(health.dispose);
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      const me = Member(id: 'me', name: 'Tester');
      void show(String mediaId) => session.show(
        members: const [me],
        me: me,
        host: 'me',
        state: PlaybackState(
          mediaId: mediaId,
          playing: false,
          position: 0,
          refTime: 0,
          rate: 1,
          version: 1,
        ),
      );
      show('nf:80100172');
      await tester.pumpWidget(
        app(
          await testPrefs(),
          RoomView(
            title: 'Movie',
            app: StreamingApp.youtube,
            session: session,
            player: _Player(counts),
            health: health,
            voice: null,
            events: const [],
            chatInput: chat,
            videoInput: video,
            onSend: () {},
            onLoadVideo: () {},
            onResync: () {},
            onStats: () {},
            onInvite: () {},
            onPassRemote: () {},
          ),
        ),
      );
      expect(counts.mounted, 0);
      show('aqz-KE-bpKQ');
      await tester.pump();
      expect(counts.mounted, 1);
      show('nf:80100172');
      await tester.pump();
      expect(find.text('Native player'), findsNothing);
      expect(counts.disposed, 0);
      show('aqz-KE-bpKQ');
      await tester.pump();
      expect(find.text('Native player'), findsOneWidget);
      expect(counts.mounted, 1);
      await tester.pumpWidget(const SizedBox());
      expect(counts.disposed, 1);
    },
  );
}
