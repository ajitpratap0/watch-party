import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  ConnectionStatus currentStatus = ConnectionStatus.closed;
  @override
  void start() {}
  @override
  void send(Map<String, Object?> msg) => sent.add(msg);
  @override
  Future<void> close() async {
    await incoming.close();
    await super.close();
  }

  void welcome({
    Object? chatOn,
    Object? voiceOn,
    String? appId,
    String? host = 'host',
  }) {
    const guest = {'id': 'guest', 'name': 'Guest'};
    currentStatus = ConnectionStatus.connected;
    incoming.add(
      ServerMessage.fromJson({
        't': 'welcome',
        'you': guest,
        'host': host,
        'members': [
          guest,
          {'id': 'host', 'name': 'Host'},
        ],
        'appId': ?appId,
        'chatOn': ?chatOn,
        'voiceOn': ?voiceOn,
        'state': {
          'mediaId': null,
          'position': 0,
          'refTime': 0,
          'playing': false,
          'rate': 1,
          'version': 0,
        },
        'now': 0,
      })!,
    );
  }
}

class _Voice extends CloudflareVoice {
  _Voice() : super(api: fakeApi(), code: 'ABCDEFGH', announce: (_) {});
  int reannouncements = 0;
  int leaves = 0;
  bool? mutedAtJoin;
  Completer<void>? joinResult;
  Completer<void>? leaveResult;
  int joins = 0;

  @override
  bool hourlyLimitReached = false;

  @override
  DateTime? hourlyRetryAt;

  @override
  void reannounce() => reannouncements++;
  @override
  Future<void> leave() async {
    leaves++;
    await leaveResult?.future;
    status.value = VoiceStatus.off;
  }

  @override
  Future<void> join() async {
    joins++;
    mutedAtJoin = muted.value;
    if (joinResult != null) {
      status.value = VoiceStatus.joining;
      await joinResult!.future;
      return;
    }
    hourlyLimitReached = true;
    status.value = VoiceStatus.failed;
    throw ApiException(429, 'private server detail');
  }
}

void main() {
  late _Client client;
  late PartySession session;
  late _Voice voice;
  setUp(() {
    client = _Client();
    voice = _Voice();
    session = PartySession('ABCDEFGH', client)..voice = voice;
  });
  tearDown(() async {
    voice.leaveResult = null;
    session.dispose();
    await voice.dispose();
  });

  Future<void> mount(
    WidgetTester tester, {
    bool joinMuted = false,
    ValueChanged<ChatMessage>? onMessageAction,
    ValueChanged<ScrollMetrics>? onChatViewportChanged,
  }) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final chat = TextEditingController();
    final video = TextEditingController();
    final health = ValueNotifier(SyncHealth.ok);
    addTearDown(chat.dispose);
    addTearDown(video.dispose);
    addTearDown(health.dispose);
    await tester.pumpWidget(
      app(
        await testPrefs({'join_muted': joinMuted}),
        RoomView(
          title: 'Movie night',
          app: StreamingApp.youtube,
          session: session,
          player: const Text('YouTube player'),
          health: health,
          voice: voice,
          events: const [],
          onMessageAction: onMessageAction,
          onChatViewportChanged: onChatViewportChanged,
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
  }

  testWidgets('disabled chat clears the displayed history across welcomes', (
    tester,
  ) async {
    client.welcome();
    await mount(tester);
    final message = ChatReceived(
      ChatMessage(
        id: 'first',
        from: session.me!,
        text: 'Previously visible',
        at: 1,
      ),
    );
    client.incoming.add(message);
    await tester.pump();
    expect(find.text('Previously visible'), findsOneWidget);
    client.welcome(chatOn: false);
    client.incoming.add(message);
    await tester.pump();
    expect(session.chat, isEmpty);
    expect(find.byTooltip('Send'), findsNothing);
    client.welcome(chatOn: true);
    await tester.pump();
    expect(find.text('Previously visible'), findsNothing);
    expect(find.byTooltip('Send'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'message action follows the ID and scrolling reports viewport changes',
    (tester) async {
      client.welcome();
      final selected = <ChatMessage>[];
      final viewports = <ScrollMetrics>[];
      await mount(
        tester,
        onMessageAction: selected.add,
        onChatViewportChanged: viewports.add,
      );
      for (var i = 0; i < 40; i++) {
        client.incoming.add(
          ChatReceived(
            ChatMessage(id: 'm$i', from: session.me!, text: 'Same text', at: 1),
          ),
        );
      }
      await tester.pump();
      final message = find.byKey(const ValueKey('m39'));
      final element = tester.element(message);
      client.incoming.add(
        ChatReceived(
          ChatMessage(id: 'm40', from: session.me!, text: 'Same text', at: 1),
        ),
      );
      await tester.pump();
      expect(tester.element(message), same(element));
      await tester.longPress(message);
      expect(selected.single.id, 'm39');
      await tester.drag(find.byType(ListView), const Offset(0, 120));
      // The fake socket keeps the indeterminate connection bar animating.
      await tester.pump();
      expect(viewports.last.pixels, greaterThan(0));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('disabled chat blocks sends but preserves room reactions', () {
    client.welcome(chatOn: false);
    session.sendChat('hello');
    session.react(reactions.first);
    expect(client.sent, [Outgoing.react(reactions.first)]);
  });

  test(
    'malformed flags and missing reconnect fields never reopen disabled modes',
    () {
      client.welcome(chatOn: 'false', voiceOn: 1);
      expect((session.chatOn, session.voiceOn), (false, false));
      client.welcome();
      expect((session.chatOn, session.voiceOn), (false, false));
      client.incoming.add(
        ChatReceived(
          ChatMessage(id: 'msg', from: session.me!, text: 'old message', at: 0),
        ),
      );
      expect(session.chat, isEmpty);
      client.welcome(chatOn: true, voiceOn: true);
      expect((session.chatOn, session.voiceOn), (true, true));
    },
  );

  test(
    'a reconnect with voice disabled releases audio without reannouncing',
    () async {
      client.welcome();
      voice.status.value = VoiceStatus.live;
      client.welcome(voiceOn: false);
      await pumpEventQueue();
      expect(voice.reannouncements, 1);
      expect(voice.leaves, 1);
      expect(voice.status.value, VoiceStatus.off);
    },
  );

  testWidgets('room settings override a stale preview before media loads', (
    tester,
  ) async {
    client.welcome(appId: 'netflix', chatOn: false, voiceOn: false);
    await mount(tester);
    expect(
      find.byWidgetPredicate(
        (w) => w is AppBadge && w.app == StreamingApp.netflix,
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Host, host'), findsOneWidget);
    expect(find.text('YouTube player'), findsNothing);
    expect(find.byTooltip('Send'), findsNothing);
    expect(find.text('Join voice'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'only the host can start a companion title after reopening an empty room',
    (tester) async {
      session.status = ConnectionStatus.connected;
      client.welcome(appId: 'netflix', host: null, chatOn: false);
      await mount(tester);
      expect(find.text('Waiting for the host to pick'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);

      client.welcome(appId: 'netflix', host: 'guest', chatOn: false);
      await tester.pump();
      expect(find.text('Paste a link to start'), findsNothing);
      expect(find.byTooltip('Pass remote').hitTestable(), findsOneWidget);
      expect(find.text('Join voice').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Choose Netflix title'));
      await tester.pumpAndSettle();
      Finder field(String key) => find.descendant(
        of: find.byKey(ValueKey('$key-netflix')),
        matching: find.byType(TextField),
      );
      await tester.enterText(field('title'), '   ');
      await tester.tap(find.text('Share title'));
      await tester.pump();
      expect(client.sent, isEmpty);
      await tester.enterText(field('title'), '  Our movie  ');
      await tester.enterText(field('episode'), 'S1 E3');
      await tester.enterText(
        field('link'),
        'https://www.netflix.com/title/80100172?trackId=42',
      );
      await tester.enterText(field('position'), '12:34');
      // The socket can fail before the session receives the status update.
      client.currentStatus = ConnectionStatus.reconnecting;
      await tester.ensureVisible(find.text('Share title'));
      await tester.tap(find.text('Share title'));
      await tester.pump();
      expect(client.sent, isEmpty);
      expect(find.text('  Our movie  '), findsOneWidget);
      client.welcome(appId: 'netflix', host: 'guest', chatOn: false);
      await tester.pump();
      await tester.tap(find.text('Share title'));
      await tester.pump();
      expect(client.sent.single, {
        't': 'ctl',
        'op': 'load',
        'mediaId': 'nf:80100172',
        'title': 'Our movie · S1 E3',
        'pos': 754.0,
      });
      void episode(String title, int version) => client.incoming.add(
        StateUpdate(
          PlaybackState(
            mediaId: 'nf:80100172',
            mediaTitle: title,
            playing: false,
            position: version == 1 ? 754 : 0,
            refTime: 0,
            rate: 1,
            version: version,
          ),
          by: 'guest',
        ),
      );
      episode('Our movie · S1 E3', 1);
      await tester.pumpAndSettle();
      expect(find.text('Watch together'), findsOneWidget);
      expect(find.text('Our movie · S1 E3'), findsOneWidget);
      expect(find.text('YouTube link'), findsNothing);
      await tester.ensureVisible(find.text('Change title'));
      await tester.tap(find.text('Change title'));
      await tester.pumpAndSettle();
      expect(find.text('S1 E3'), findsOneWidget);
      await tester.ensureVisible(field('episode'));
      // The synchronous fake socket was created outside the widget test's
      // clock. Flush focus from the previous sheet before entering text.
      FocusManager.instance.applyFocusChangesIfNeeded();
      await tester.enterText(field('episode'), 'S1 E4');
      await tester.pump();
      expect(
        tester.widget<TextField>(field('episode')).controller!.text,
        'S1 E4',
      );
      expect(find.text('Our movie · S1 E4'), findsOneWidget);
      await tester.ensureVisible(find.text('Share episode'));
      await tester.tap(find.text('Share episode'));
      await tester.tap(find.text('Share episode'));
      expect(client.sent, hasLength(2));
      expect(client.sent.last['mediaId'], 'nf:80100172');
      expect(client.sent.last['title'], 'Our movie · S1 E4');
      expect(client.sent.last['pos'] ?? 0, 0);
      episode('Our movie · S1 E4', 2);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Change title'));
      await tester.tap(find.text('Change title'));
      await tester.pumpAndSettle();
      expect(find.text('Switch to YouTube'), findsOneWidget);
      // A transfer cannot confirm a time-only edit of the same episode.
      FocusManager.instance.applyFocusChangesIfNeeded();
      await tester.enterText(field('position'), '03:21');
      await tester.ensureVisible(find.text('Share episode'));
      await tester.tap(find.text('Share episode'));
      await tester.pump();
      expect(client.sent.last['pos'], 201.0);
      client.incoming.add(MembersUpdate(session.members, host: 'host'));
      await tester.pump();
      expect(find.text('The room changed'), findsOneWidget);
      expect(find.text('Share episode'), findsNothing);
      expect(client.sent, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('switching a Netflix room to YouTube requires a confirmed load', (
    tester,
  ) async {
    session.status = ConnectionStatus.connected;
    client.welcome(appId: 'netflix', host: 'guest', chatOn: false);
    client.incoming.add(
      StateUpdate(
        const PlaybackState(
          mediaId: 'nf:80100172',
          mediaTitle: 'Night Shift · S1 E3',
          playing: false,
          position: 754,
          refTime: 0,
          rate: 1,
          version: 1,
        ),
        by: 'guest',
      ),
    );
    await mount(tester);
    await tester.ensureVisible(find.text('Change title'));
    await tester.tap(find.text('Change title'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Switch to YouTube'));
    await tester.tap(find.text('Switch to YouTube'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://youtu.be/dQw4w9WgXcQ',
    );
    await tester.tap(find.text('Play for everyone'));
    await tester.pump();
    expect(client.sent.single, Outgoing.load('dQw4w9WgXcQ'));
    expect(find.text('Watch on YouTube'), findsOneWidget);
    expect(find.text('YouTube player'), findsNothing);
    client.incoming.add(
      StateUpdate(
        const PlaybackState(
          mediaId: 'dQw4w9WgXcQ',
          playing: false,
          position: 0,
          refTime: 0,
          rate: 1,
          version: 2,
        ),
        by: 'guest',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Watch on YouTube'), findsNothing);
    expect(find.text('YouTube player'), findsOneWidget);
    expect(find.text('Change title'), findsNothing);
  });

  testWidgets(
    'legacy rooms allow both modes and each new welcome is authoritative',
    (tester) async {
      client.welcome();
      await mount(tester);
      expect(find.byTooltip('Send'), findsOneWidget);
      expect(find.text('Join voice'), findsOneWidget);
      client.welcome(chatOn: false, voiceOn: true);
      await tester.pump();
      expect(find.byTooltip('Send'), findsNothing);
      expect(find.text('Join voice'), findsOneWidget);
      client.welcome(chatOn: true, voiceOn: false);
      await tester.pump();
      expect(find.byTooltip('Send'), findsOneWidget);
      expect(find.text('Join voice'), findsNothing);
    },
  );

  testWidgets('hourly limit remains visible after the toast expires', (
    tester,
  ) async {
    client.welcome();
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester);
    tester.view.physicalSize = const Size(360, 800) * 3;
    await tester.pump();
    await tester.tap(find.text('Join voice'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Voice · hourly limit reached'), findsOneWidget);
    expect(
      find.byTooltip(
        'You’ve reached the hourly voice limit. Try joining again later.',
      ),
      findsOneWidget,
    );
    expect(find.text('Join voice'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('quota estimate uses localized time after the toast expires', (
    tester,
  ) async {
    client.welcome();
    voice.hourlyRetryAt = DateTime(2026, 12, 19, 21, 5, 1);
    await mount(tester);
    await tester.tap(find.text('Join voice'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(milliseconds: 500));
    final context = tester.element(find.text('Voice · hourly limit reached'));
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      const TimeOfDay(hour: 21, minute: 6),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    expect(
      find.byTooltip(
        'You’ve reached the hourly voice limit. Estimated retry after $time.',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('join muted applies before the microphone can be published', (
    tester,
  ) async {
    client.welcome();
    await mount(tester, joinMuted: true);
    await tester.tap(find.text('Join voice'));
    await tester.pump();
    expect(voice.mutedAtJoin, isTrue);
  });

  testWidgets(
    'joining voice exposes progress and an accessible cancel action',
    (tester) async {
      client.welcome();
      await mount(tester);
      final reactionPosition = tester.getTopLeft(find.text('🔥'));
      voice.status.value = VoiceStatus.joining;
      await tester.pump();
      expect(tester.getTopLeft(find.text('🔥')), reactionPosition);
      expect(find.bySemanticsLabel('Connecting to voice'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Join voice'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(voice.leaves, 1);
      expect(find.text('Join voice'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(tester.getTopLeft(find.text('🔥')), reactionPosition);
      voice.status.value = VoiceStatus.live;
      await tester.pump();
      expect(tester.getTopLeft(find.text('🔥')), reactionPosition);
    },
  );

  for (final size in [const Size(320, 568), const Size(873, 393)]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('voice progress fits ${size.width} dp at text $scale', (
        tester,
      ) async {
        client.welcome();
        voice.status.value = VoiceStatus.joining;
        await mount(tester);
        tester.view.physicalSize = size * 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('Cancel'));
        await tester.pump();
        expect(find.text('Cancel').hitTestable(), findsOneWidget);
        final target = find.ancestor(
          of: find.text('Cancel'),
          matching: find.byType(TextButton),
        );
        expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
      });
    }
  }

  testWidgets('voice quota failure explains when to retry without raw errors', (
    tester,
  ) async {
    client.welcome();
    await mount(tester);
    await tester.tap(find.text('Join voice'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(voice.mutedAtJoin, isFalse);
    expect(find.textContaining('hourly voice limit'), findsOneWidget);
    expect(find.textContaining('private server detail'), findsNothing);
  });

  testWidgets(
    'cancelled join suppresses late failure and blocks duplicate taps',
    (tester) async {
      client.welcome();
      voice.joinResult = Completer<void>();
      voice.leaveResult = Completer<void>();
      addTearDown(() {
        if (!voice.joinResult!.isCompleted) voice.joinResult!.complete();
        final leaving = voice.leaveResult;
        if (leaving != null && !leaving.isCompleted) leaving.complete();
      });
      await mount(tester);
      await tester.tap(find.text('Join voice'));
      await tester.tap(find.text('Join voice'), warnIfMissed: false);
      await tester.pump();
      expect(voice.joins, 1);
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(find.text('Cancelling…'), findsOneWidget);
      voice.joinResult!.completeError(
        ApiException(503, 'private server detail'),
      );
      await tester.pump();
      expect(find.textContaining('Voice didn’t connect'), findsNothing);
      voice.leaveResult!.complete();
      await tester.pump();
      expect(find.text('Join voice'), findsOneWidget);
      expect(find.textContaining('private server detail'), findsNothing);
    },
  );
}
