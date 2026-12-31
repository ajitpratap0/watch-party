import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Player implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  @override
  YoutubePlayerValue value = YoutubePlayerValue();
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;

  void fullscreen(bool enabled) {
    value = YoutubePlayerValue(
      fullScreenOption: FullScreenOption(enabled: enabled),
    );
    changes.add(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Model the plugin's portal-owned player without creating a native WebView.
class _Surface extends StatefulWidget {
  const _Surface({super.key});
  @override
  State<_Surface> createState() => _SurfaceState();
}

class _SurfaceState extends State<_Surface> {
  final portal = OverlayPortalController();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) portal.show();
    });
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: portal,
    overlayChildBuilder: (_) => Align(
      alignment: Alignment.topCenter,
      child: Semantics(
        label: 'Native player controls',
        button: true,
        onTap: () {},
        child: const SizedBox(width: 200, height: 40),
      ),
    ),
    child: const SizedBox.expand(),
  );
}

/// The plugin's loading cover: it follows the player's place in the page, but
/// paints in the overlay above it.
class _Cover extends StatefulWidget {
  const _Cover({super.key});
  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  final portal = OverlayPortalController();
  final link = LayerLink();
  int taps = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) portal.show();
    });
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: portal,
    overlayChildBuilder: (_) => Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          child: CompositedTransformFollower(
            link: link,
            showWhenUnlinked: false,
            child: GestureDetector(
              onTap: () => taps++,
              child: const SizedBox(
                width: 1000,
                height: 600,
                child: ColoredBox(color: Color(0xFF120B30)),
              ),
            ),
          ),
        ),
      ],
    ),
    child: CompositedTransformTarget(
      link: link,
      child: const SizedBox.expand(),
    ),
  );
}

void main() {
  late FakeSession session;
  late _Player player;
  late CloudflareVoice voice;
  late TextEditingController chat;
  late TextEditingController video;
  late ValueNotifier<SyncHealth> health;
  late GlobalKey<_SurfaceState> surface;

  setUp(() {
    session = FakeSession()
      ..show(
        members: const [Member(id: 'me', name: 'Me')],
        me: const Member(id: 'me', name: 'Me'),
        host: 'me',
        state: const PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: false,
          position: 245,
          refTime: 0,
          rate: 1,
          version: 1,
        ),
      );
    player = _Player();
    voice = CloudflareVoice(api: fakeApi(), code: 'ABCDEFGH', announce: (_) {});
    chat = TextEditingController(text: 'Preserved draft');
    video = TextEditingController();
    health = ValueNotifier(SyncHealth.ok);
    surface = GlobalKey<_SurfaceState>();
  });

  tearDown(() async {
    session.dispose();
    await voice.dispose();
    await player.changes.close();
    chat.dispose();
    video.dispose();
    health.dispose();
  });

  Future<void> mount(
    WidgetTester tester, {
    _Player? controller,
    Widget? media,
  }) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        RoomView(
          title: 'Movie night',
          app: StreamingApp.youtube,
          session: session,
          player: media ?? _Surface(key: surface),
          playerController: controller ?? player,
          playerRecovery: TextButton(
            onPressed: () {},
            child: const Text('Retry player'),
          ),
          health: health,
          voice: voice,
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
    await tester.pump();
  }

  testWidgets('the player’s loading cover never hides “Nothing playing yet”', (
    tester,
  ) async {
    final video = session.state;
    void show(PlaybackState state) => session.show(
      members: session.members,
      me: session.me!,
      host: 'me',
      state: state,
    );
    show(PlaybackState.empty);
    final cover = GlobalKey<_CoverState>();
    await mount(tester, media: _Cover(key: cover));
    await tester.pump();
    final loading = cover.currentState!;
    final empty = find.text('Nothing playing yet');
    expect(empty, findsOneWidget);
    final spot = tester.getCenter(empty);
    await tester.tapAt(spot);
    expect(loading.taps, 0);

    show(video);
    await tester.pump();
    await tester.pump();
    expect(empty, findsNothing);
    expect(cover.currentState, same(loading), reason: 'the player reloaded');
    await tester.tapAt(spot);
    expect(loading.taps, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const covered = [
    'Leave room',
    'Invite friends',
    'Sync stats',
    'Join voice',
    'Heart reaction',
    'Retry player',
    'Load for everyone',
    'Send',
    'Preserved draft',
    'YouTube link',
  ];

  List<String> semanticsText(WidgetTester tester) {
    final labels = <String>[];
    void collect(SemanticsNode node) {
      final data = node.getSemanticsData();
      labels.add(data.label);
      labels.add(data.value);
      labels.add(data.hint);
      labels.add(data.tooltip);
      node.visitChildren((child) {
        collect(child);
        return true;
      });
    }

    collect(
      tester
          .binding
          .renderViews
          .single
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    return labels;
  }

  void expectRoomControls(WidgetTester tester, bool accessible) {
    final labels = semanticsText(tester);
    for (final label in covered) {
      expect(
        labels.any((text) => text.contains(label)),
        accessible,
        reason: label,
      );
    }
    expect(labels, contains('Native player controls'));
  }

  testWidgets(
    'fullscreen hides covered controls and restores them without remounting player',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await mount(tester);
      expectRoomControls(tester, true);
      final originalSurface = surface.currentState;
      final originalVoiceControl = tester.element(find.text('Join voice'));
      final originalPlayback = session.state;
      for (var i = 0; i < 2; i++) {
        player.fullscreen(true);
        await tester.pump();
        session.roomChat.add(
          ChatMessage(
            id: 'm$i',
            from: session.me!,
            text: 'Covered message $i',
            at: i,
          ),
        );
        await tester.pump();
        expect(
          semanticsText(tester).join(),
          isNot(contains('Covered message $i')),
        );
        expectRoomControls(tester, false);
        expect(surface.currentState, same(originalSurface));
        expect(
          tester.element(find.text('Join voice')),
          same(originalVoiceControl),
        );
        player.fullscreen(false);
        await tester.pump();
        expect(semanticsText(tester).join(), contains('Covered message $i'));
        expectRoomControls(tester, true);
        expect(surface.currentState, same(originalSurface));
        expect(
          tester.element(find.text('Join voice')),
          same(originalVoiceControl),
        );
      }
      expect(session.state, same(originalPlayback));
      expect(chat.text, 'Preserved draft');
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
  );

  testWidgets(
    'guest fullscreen keeps portal controls accessible over a landscape keyboard',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final nativeControls = contains(
        isSemantics(
          label: 'Native player controls',
          isButton: true,
          hasTapAction: true,
        ),
      );

      session.show(
        members: const [
          Member(id: 'me', name: 'Me'),
          Member(id: 'host', name: 'Host'),
        ],
        me: const Member(id: 'me', name: 'Me'),
        host: 'host',
      );
      await mount(tester);
      final originalSurface = surface.currentState!;
      tester.view.physicalSize = const Size(568, 320);
      await tester.pump();
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        nativeControls,
      );
      await tester.showKeyboard(find.byType(TextField));
      tester.view.viewInsets = const FakeViewPadding(bottom: 160);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(find.byKey(surface), findsNothing);

      player.fullscreen(true);
      await tester.pump();
      expectRoomControls(tester, false);
      // Raw semantics also contain hidden nodes. Check what can be reached.
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        nativeControls,
      );
      expect(surface.currentState, same(originalSurface));

      player.fullscreen(false);
      await tester.pump();
      expect(find.byTooltip('Send').hitTestable(), findsOneWidget);
      expect(semanticsText(tester), contains('Preserved draft'));
      expect(chat.text, 'Preserved draft');
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        nativeControls,
      );
      expect(surface.currentState, same(originalSurface));
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
  );

  testWidgets('initial fullscreen is respected before any controller event', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    player.fullscreen(true);
    await mount(tester);
    expectRoomControls(tester, false);
    player.fullscreen(false);
    await tester.pump();
    expectRoomControls(tester, true);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('hidden companion player does not suppress room controls', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    player.fullscreen(true);
    await mount(tester);
    expectRoomControls(tester, false);
    final originalSurface = surface.currentState;
    final originalPlayback = session.state;
    session.show(
      members: const [Member(id: 'me', name: 'Me')],
      me: const Member(id: 'me', name: 'Me'),
      host: 'me',
      state: const PlaybackState(
        mediaId: 'nf:80100172',
        playing: false,
        position: 245,
        refTime: 0,
        rate: 1,
        version: 2,
      ),
    );
    await tester.pump();
    final labels = semanticsText(tester);
    for (final label in [
      'Leave room',
      'Invite friends',
      'Join voice',
      'Heart reaction',
      'Send',
      'Preserved draft',
    ]) {
      expect(labels.any((text) => text.contains(label)), isTrue, reason: label);
    }
    expect(surface.currentState, same(originalSurface));
    session.show(
      members: const [Member(id: 'me', name: 'Me')],
      me: const Member(id: 'me', name: 'Me'),
      host: 'me',
      state: originalPlayback,
    );
    await tester.pump();
    expectRoomControls(tester, false);
    player.fullscreen(false);
    await tester.pump();
    expectRoomControls(tester, true);
    expect(surface.currentState, same(originalSurface));
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets(
    'replacement controller owns semantics immediately and retired events are ignored',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final replacement = _Player()..fullscreen(true);
      addTearDown(replacement.changes.close);
      await mount(tester);
      final originalSurface = surface.currentState;
      await mount(tester, controller: replacement);
      expectRoomControls(tester, false);
      expect(surface.currentState, same(originalSurface));
      player.fullscreen(false);
      await tester.pump();
      expectRoomControls(tester, false);
      replacement.fullscreen(false);
      await tester.pump();
      expectRoomControls(tester, true);
      player.fullscreen(true);
      await tester.pump();
      expectRoomControls(tester, true);
      expect(player.changes.hasListener, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
      expect(replacement.changes.hasListener, isFalse);
      replacement.fullscreen(true);
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
}
