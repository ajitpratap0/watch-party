import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/links/netflix_shares.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

const _me = Member(id: 'one', name: 'Maya');
const _guest = Member(id: 'two', name: 'Ari');

class _Room extends FakeSession {
  final sent = <(String, String?, double?)>[];
  @override
  void load(String mediaId, {String? title, double? position}) =>
      sent.add((mediaId, title, position));

  void transfer(String host) =>
      show(members: const [_me, _guest], me: _me, host: host);
}

void main() {
  const channel = MethodChannel('app.watchparty/netflix_share');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late NetflixShares inbox;
  late AppPrefs prefs;
  late _Room room;
  const now = 1781210900000;
  Finder field(String name) => find.byKey(ValueKey('$name-netflix'));
  String value(WidgetTester tester, String name) =>
      tester.widget<GlassField>(field(name)).controller.text;

  Future<void> mount(
    WidgetTester tester, {
    String? host,
    Size size = phone,
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    prefs = await testPrefs();
    await prefs.bindAccount('one');
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'take'
          ? {
              'id': 'ad67f2e9-d4c7-406e-8556-3d45eb17fc62',
              'ref': '80100172',
              'createdAt': now,
            }
          : null,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    inbox = NetflixShares(
      prefs,
      await SharedPreferences.getInstance(),
      nowMs: () => now,
    );
    addTearDown(() {
      inbox.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    final Widget home;
    if (host == null) {
      home = SignedInShell(
        userName: 'Maya',
        isGuest: false,
        api: fakeApi(),
        onProfile: () {},
      );
    } else {
      final chat = TextEditingController();
      final video = TextEditingController();
      final health = ValueNotifier(SyncHealth.ok);
      addTearDown(chat.dispose);
      addTearDown(video.dispose);
      addTearDown(health.dispose);
      room = _Room()
        ..state = const PlaybackState(
          mediaId: 'nf:81234567',
          mediaTitle: 'Current show · S2 E2',
          playing: false,
          position: 242,
          refTime: 0,
          rate: 1,
          version: 8,
        )
        ..transfer(host);
      addTearDown(room.dispose);
      home = RoomView(
        title: 'Movie night',
        app: StreamingApp.netflix,
        session: room,
        player: const SizedBox.shrink(),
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
      );
    }
    await tester.pumpWidget(
      NetflixShareScope(shares: inbox, child: app(prefs, home)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> review(WidgetTester tester) async {
    await tester.tap(find.text('Review Netflix link'));
    await tester.pumpAndSettle();
    expect(value(tester, 'title'), isEmpty);
    expect(value(tester, 'episode'), isEmpty);
    expect(value(tester, 'position'), isEmpty);
    expect(value(tester, 'link'), 'https://www.netflix.com/title/80100172');
    expect(inbox.pending, isNull);
  }

  testWidgets(
    'signed-in shell waits for Review and hides a draft on account change',
    (tester) async {
      await mount(tester, size: const Size(320, 568));
      expect(find.byType(CreatePartyScreen), findsNothing);
      await review(tester);
      expect(find.byType(CreatePartyScreen), findsOneWidget);
      await prefs.bindAccount('two');
      await prefs.bindAccount('one');
      await tester.pumpAndSettle();
      expect(find.byType(CreatePartyScreen), findsNothing);
      expect(find.textContaining('Your account changed'), findsOneWidget);
    },
  );

  testWidgets('dismiss is local and remains usable at large text sizes', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester, size: const Size(320, 568));
    await tester.tap(find.byTooltip('Dismiss Netflix link'));
    await tester.pumpAndSettle();
    expect(find.text('Review Netflix link'), findsNothing);
    expect(find.byType(CreatePartyScreen), findsNothing);
    expect(inbox.pending, isNull);
  });

  testWidgets(
    'only the host can review a new title and must explicitly share it',
    (tester) async {
      await mount(tester, host: 'two');
      expect(find.text('Review Netflix link'), findsNothing);
      expect(inbox.pending, isNotNull);
      room.transfer('one');
      await tester.pumpAndSettle();
      await review(tester);
      expect(room.sent, isEmpty);
      expect(room.state.mediaTitle, 'Current show · S2 E2');
      await tester.enterText(field('title'), 'New show');
      await tester.ensureVisible(find.text('Share title'));
      await tester.tap(find.text('Share title'));
      await tester.pump();
      expect(room.sent, [('nf:80100172', 'New show', 0.0)]);
    },
  );

  testWidgets('a warm share waits behind the editor without overwriting it', (
    tester,
  ) async {
    await mount(tester);
    await review(tester);
    await tester.enterText(field('title'), 'My first draft');
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {
        'id': 'ad67f2e9-d4c7-406e-8556-3d45eb17fc63',
        'ref': '88123456',
        'createdAt': now,
      },
    );
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('changed')),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('Review Netflix link'), findsNothing);
    expect(value(tester, 'title'), 'My first draft');
    expect(value(tester, 'link'), 'https://www.netflix.com/title/80100172');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review Netflix link'));
    await tester.pumpAndSettle();
    expect(value(tester, 'link'), 'https://www.netflix.com/title/88123456');
    expect(value(tester, 'title'), isEmpty);
  });

  testWidgets('a pending link leaves room reactions reachable on a phone', (
    tester,
  ) async {
    // Use the shipped label widths. The square test font wraps both
    // countdown choices onto their own rows at this viewport.
    await tester.runAsync(() async {
      for (final font in ['NunitoSans', 'SpaceGrotesk']) {
        final loader = FontLoader(font)
          ..addFont(rootBundle.load('assets/fonts/$font-Bold.ttf'));
        await loader.load();
      }
    });
    await mount(tester, host: 'one');
    expect(find.byTooltip('Heart reaction').hitTestable(), findsOneWidget);
    expect(
      find.byTooltip('Dismiss Netflix link').hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('losing the remote invalidates the editor even if it returns', (
    tester,
  ) async {
    await mount(tester, host: 'one');
    await review(tester);
    room.transfer('two');
    room.transfer('one');
    await tester.pumpAndSettle();
    expect(find.textContaining('The room changed'), findsOneWidget);
    expect(find.text('Share title'), findsNothing);
    expect(room.sent, isEmpty);
  });
}
