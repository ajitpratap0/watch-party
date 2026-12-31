import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/background_chat.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/reaction_overlay.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  @override
  ConnectionStatus currentStatus = ConnectionStatus.connected;
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  void start() => statuses.add(currentStatus);
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    await incoming.close();
    await statuses.close();
    await super.close();
  }

  void report(ConnectionStatus status) {
    currentStatus = status;
    statuses.add(status);
  }

  static const me = Member(id: 'me', name: 'Me');
  static const guest = Member(id: 'guest', name: 'Guest');
  void welcome({String host = 'me', int now = 0, int? chatSince}) =>
      incoming.add(
        Welcome(
          you: me,
          host: host,
          members: const [me, guest],
          state: PlaybackState.empty,
          serverNow: now,
          chatSince: chatSince,
        ),
      );
}

class _Player implements YoutubePlayerController {
  @override
  YoutubePlayerValue get value => YoutubePlayerValue();
  @override
  Stream<YoutubeVideoState> get videoStateStream => const Stream.empty();
  @override
  Stream<YoutubePlayerValue> get stream => const Stream.empty();
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Client client;
  Future<void> mount(WidgetTester tester, {bool voice = false}) async {
    client = _Client();
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PartyScreen.testing(
          api: fakeApi({
            'GET /api/voice': {'enabled': voice},
          }),
          code: 'ABCDEFGH',
          title: 'Movie night',
          clientFactory: () => client,
          playerFactory: _Player.new,
          playerBuilder: (_) => const SizedBox.shrink(key: ValueKey('player')),
        ),
      ),
    );
    client.welcome();
    await tester.pump();
  }

  RoomView room(WidgetTester tester) => tester.widget(find.byType(RoomView));
  Future<void> send(WidgetTester tester, String text) async {
    room(tester).chatInput.text = text;
    await tester.tap(find.byTooltip('Send'));
    await tester.pump();
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  }

  testWidgets('a reply that failed over another app is kept for review', (
    tester,
  ) async {
    Object? unsent = ['On my way'];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      BackgroundChat.channel,
      (MethodCall call) async => call.method == 'hide' ? unsent : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        BackgroundChat.channel,
        null,
      ),
    );
    await mount(tester);
    Future<void> switchApps() async {
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump();
    }

    final review = find.byTooltip('Review messages');
    expect(review, findsNothing);
    await switchApps();
    expect(review, findsOneWidget);
    expect(find.textContaining('may not have been sent'), findsOneWidget);

    client.incoming.add(
      const ChatReceived(
        ChatMessage(id: 'late', from: _Client.me, text: 'On my way', at: 1),
      ),
    );
    await tester.pump();
    expect(review, findsNothing, reason: 'it arrived after all');

    unsent = null;
    await switchApps();
    expect(review, findsNothing);
    await dispose(tester);
  });

  testWidgets('returning after a long silence says chat may be missing', (
    tester,
  ) async {
    await mount(tester);
    final gap = find.text('You were disconnected and may have missed messages');
    Future<void> back(int now) async {
      client.report(ConnectionStatus.reconnecting);
      client.report(ConnectionStatus.connected);
      client.welcome(now: now);
      await tester.pump();
    }

    const start = 1000000;
    client.incoming.add(const Pong(clientSent: 0, serverTime: start));
    await back(start + 3000);
    expect(gap, findsNothing);

    await back(start + 60000);
    expect(gap, findsOneWidget);
    await back(start + 120000);
    expect(gap, findsOneWidget, reason: 'nothing was said in between');

    client.incoming.add(
      const ChatReceived(
        ChatMessage(
          id: 'm1',
          from: _Client.guest,
          text: 'Back?',
          at: start + 121000,
        ),
      ),
    );
    await back(start + 200000);
    expect(gap, findsNWidgets(2));
    await dispose(tester);
  });

  testWidgets('a returning phone gets only the chat it missed', (tester) async {
    await mount(tester);
    final session = room(tester).session;
    const start = 1000000;
    ChatMessage said(String id, int at, {Member from = _Client.guest}) =>
        ChatMessage(id: id, from: from, text: 'Text $id', at: at);
    client.incoming.add(ChatReceived(said('m1', start)));
    await send(tester, 'Text mine');
    client.report(ConnectionStatus.reconnecting);
    await tester.pump();
    final review = find.byTooltip('Review messages');
    expect(review, findsOneWidget);

    client.report(ConnectionStatus.connected);
    client.welcome(now: start + 60000, chatSince: start - 1000);
    client.incoming.add(
      MissedChat([
        said('m1', start),
        said('mine', start + 1000, from: _Client.me),
        said('m2', start + 2000),
      ]),
    );
    await tester.pump();
    expect(session.chat.map((m) => m.id), ['m1', 'mine', 'm2']);
    expect(session.chat.last.at, start + 2000);
    expect(review, findsNothing, reason: 'the room did get it');
    final gap = find.text('You were disconnected and may have missed messages');
    expect(gap, findsNothing);

    // Away for longer than the room remembers.
    client.report(ConnectionStatus.reconnecting);
    client.report(ConnectionStatus.connected);
    client.welcome(now: start + 900000, chatSince: start + 360000);
    await tester.pump();
    expect(gap, findsOneWidget);
    await dispose(tester);
  });

  testWidgets('busy chat leaves the player and room controls alone', (
    tester,
  ) async {
    await mount(tester);
    final session = room(tester).session;
    final viewers = [
      _Client.me,
      _Client.guest,
      for (var i = 2; i < 8; i++) Member(id: 'u$i', name: 'Viewer $i'),
    ];
    client.incoming.add(MembersUpdate(viewers, host: 'me'));
    await tester.pump();
    expect(
      find.bySemanticsLabel(RegExp('People in the room, 8')),
      findsOneWidget,
    );
    expect(find.text('Viewer 7 joined the room'), findsOneWidget);

    final media = find.byKey(const ValueKey('room-media'));
    // Hidden until there's a video, but mounted.
    final player = find.byWidget(room(tester).player, skipOffstage: false);
    final playerElement = tester.element(player);
    final controls = find.byKey(const ValueKey('room-actions'));
    final mediaElement = tester.element(media);
    final controlsElement = tester.element(controls);
    final now = DateTime.now().millisecondsSinceEpoch + 1000;
    void deliver(int i) => client.incoming.add(
      ChatReceived(
        ChatMessage(
          id: 'm$i',
          from: viewers[i % viewers.length],
          text: 'Message $i',
          at: now + i,
        ),
      ),
    );
    var mediaBuilds = 0;
    var playerBuilds = 0;
    var controlsBuilds = 0;
    final initialOrderings = session.roomChat.orderingCount;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (identical(element, mediaElement)) mediaBuilds++;
      if (identical(element, playerElement)) playerBuilds++;
      if (identical(element, controlsElement)) controlsBuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    for (var i = 0; i < 200; i++) {
      deliver(i);
      if (i % 20 == 19) await tester.pump();
    }
    expect(session.chat.length, 200);
    expect(find.text('Message 199'), findsOneWidget);
    client.incoming.add(
      const ReactionReceived(from: 'guest', emoji: '🔥', at: 0),
    );
    await tester.pump();
    expect(
      tester.state<ReactionOverlayState>(find.byType(ReactionOverlay)).visible,
      hasLength(1),
    );
    deliver(200);
    await tester.pump();
    expect(session.chat.length, 200);
    expect(session.chat.first.id, 'm1');
    expect(find.text('Message 200'), findsOneWidget);
    expect((mediaBuilds, playerBuilds, controlsBuilds), (0, 0, 0));
    expect(tester.element(media), same(mediaElement));
    expect(tester.element(controls), same(controlsElement));
    final chatOrderings = session.roomChat.orderingCount;
    expect(chatOrderings - initialOrderings, lessThanOrEqualTo(11));

    InitialsAvatar avatar(String name) => tester
        .widgetList<InitialsAvatar>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(InitialsAvatar),
          ),
        )
        .firstWhere((avatar) => avatar.name == name);
    // Your own messages sit on the right without an avatar.
    expect(() => avatar('Me'), throwsStateError);
    expect(avatar('Viewer 6').ring, isNull);
    expect(avatar('Viewer 7').ring, isNull);
    for (var i = 0; i < 10; i++) {
      client.incoming.add(const VoiceUpdate([]));
      await tester.pump();
    }
    client.incoming.add(MembersUpdate(viewers, host: 'u7'));
    await tester.pump();
    expect(avatar('Viewer 6').ring, isNull);
    expect(avatar('Viewer 7').ring, isNotNull);
    expect(session.roomChat.orderingCount, chatOrderings);
    client.incoming.add(
      MembersUpdate([...viewers]..remove(_Client.guest), host: 'u7'),
    );
    await tester.pump();
    expect(
      find.bySemanticsLabel(RegExp('People in the room, 7')),
      findsOneWidget,
    );
    expect(room(tester).events.last.text, 'Guest left');
    expect(tester.element(player), same(playerElement));
    debugOnRebuildDirtyWidget = previous;
    expect(playerBuilds, 0);
    expect(mediaBuilds, lessThanOrEqualTo(12));
    expect(controlsBuilds, lessThanOrEqualTo(10));
    expect(
      session.roomChat.orderingCount - initialOrderings,
      lessThanOrEqualTo(12),
    );
    client.incoming.add(
      MembersUpdate([...viewers]..remove(_Client.guest), host: 'u6'),
    );
    await tester.pump();
    expect(avatar('Viewer 6').ring, isNotNull);
    expect(avatar('Viewer 7').ring, isNull);
    await dispose(tester);
  });

  testWidgets(
    'a reader keeps their scroll position, focus and draft on arrival',
    (tester) async {
      await mount(tester);
      void deliver(int i) => client.incoming.add(
        ChatReceived(
          ChatMessage(
            id: 'm$i',
            from: _Client.guest,
            text: 'Message $i',
            at: i,
          ),
        ),
      );
      for (var i = 0; i < 50; i++) {
        deliver(i);
      }
      await tester.pump();
      final controller = room(tester).chatInput;
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.controller == controller,
      );
      await tester.enterText(field, 'Unsent draft');
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus!;
      final list = find.byType(ListView);
      final scroll = tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)),
          )
          .position;
      scroll.jumpTo(450);
      await tester.pump();
      final before = scroll.pixels;
      expect(before, greaterThan(0));
      deliver(50);
      await tester.pump();
      expect(scroll.pixels, before);
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(room(tester).chatInput.text, 'Unsent draft');
      await dispose(tester);
    },
  );

  testWidgets(
    'a rejected chat can be reviewed without replacing a newer draft',
    (tester) async {
      await mount(tester);
      await send(tester, 'Original message');
      expect(room(tester).chatInput.text, isEmpty);
      room(tester).chatInput.text = 'A newer draft';
      client.incoming.add(
        const ServerError(ErrorCodes.rateLimited, 'private server detail'),
      );
      await tester.pump();
      expect(find.textContaining('Slow down'), findsOneWidget);
      expect(find.textContaining('private server detail'), findsNothing);
      await tester.tap(find.byTooltip('Review messages'));
      await tester.pumpAndSettle();
      expect(find.text('Original message'), findsOneWidget);
      expect(room(tester).chatInput.text, 'A newer draft');
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Restore draft'),
            )
            .onPressed,
        isNull,
      );
      expect(client.sent.where((m) => m['t'] == 'chat'), [
        Outgoing.chat('Original message'),
      ]);
      await dispose(tester);
    },
  );

  testWidgets('lost echo keeps a recoverable message and never resends it', (
    tester,
  ) async {
    await mount(tester);
    await send(tester, 'Uncertain message');
    await tester.pump(const Duration(seconds: 11));
    expect(find.byTooltip('Review messages'), findsOneWidget);
    expect(find.textContaining('not confirmed'), findsOneWidget);
    await tester.tap(find.byTooltip('Review messages'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Restore draft'));
    await tester.pumpAndSettle();
    expect(room(tester).chatInput.text, 'Uncertain message');
    expect(client.sent.where((m) => m['t'] == 'chat'), [
      Outgoing.chat('Uncertain message'),
    ]);
    await dispose(tester);
  });

  testWidgets(
    'an echo leaves normal sending clear without an uncertainty prompt',
    (tester) async {
      await mount(tester);
      await send(tester, 'Visible message');
      client.incoming.add(
        const ChatReceived(
          ChatMessage(
            id: 'one',
            from: _Client.me,
            text: 'Visible message',
            at: 0,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 11));
      expect(room(tester).chatInput.text, isEmpty);
      expect(find.byTooltip('Review messages'), findsNothing);
      expect(find.textContaining('not confirmed'), findsNothing);
      await dispose(tester);
    },
  );

  testWidgets(
    'a quick second submission cannot replace an unconfirmed first message',
    (tester) async {
      await mount(tester);
      await send(tester, 'First message');
      await send(tester, 'Second message');
      client.incoming.add(
        const ChatReceived(
          ChatMessage(
            id: 'second',
            from: _Client.me,
            text: 'Second message',
            at: 0,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 11));
      await tester.tap(find.byTooltip('Review messages'));
      await tester.pumpAndSettle();
      expect(find.text('First message'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Second message'),
        ),
        findsNothing,
      );
      expect(room(tester).chatInput.text, isEmpty);
      expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(2));
      await dispose(tester);
    },
  );

  testWidgets(
    'a late first message removes only its saved text and normal sending continues',
    (tester) async {
      await mount(tester);
      await send(tester, 'First');
      await send(tester, 'Second');
      client.incoming.add(
        const ChatReceived(
          ChatMessage(id: 'first', from: _Client.me, text: 'First', at: 0),
        ),
      );
      client.incoming.add(
        const ChatReceived(
          ChatMessage(id: 'second', from: _Client.me, text: 'Second', at: 0),
        ),
      );
      await tester.pump(const Duration(seconds: 11));
      expect(find.byTooltip('Review messages'), findsNothing);
      await send(tester, 'Third');
      client.incoming.add(
        const ChatReceived(
          ChatMessage(id: 'third', from: _Client.me, text: 'Third', at: 0),
        ),
      );
      await tester.pump(const Duration(seconds: 11));
      expect(room(tester).chatInput.text, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(3));
      await dispose(tester);
    },
  );

  testWidgets(
    'saved messages are bounded without silently losing submitted text',
    (tester) async {
      await mount(tester);
      for (var i = 0; i < 10; i++) {
        await send(tester, 'Saved $i');
      }
      await send(tester, 'Keep this draft');
      expect(room(tester).chatInput.text, 'Keep this draft');
      expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(10));
      await tester.tap(find.byTooltip('Review messages'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(TextButton, 'Discard saved text').first,
      );
      await tester.pumpAndSettle();
      ScaffoldMessenger.of(tester.element(find.byType(RoomView)))
          .hideCurrentSnackBar();
      await tester.pumpAndSettle();
      await send(tester, 'Now send');
      expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(11));
      await dispose(tester);
    },
  );

  for (final size in [const Size(320, 568), const Size(873, 393)]) {
    testWidgets('recovery and handover stay reachable at large text on $size', (
      tester,
    ) async {
      await mount(tester);
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'base room at large text');
      if (size.width == 320) {
        await tester.ensureVisible(find.byTooltip('Pass remote'));
        await tester.pump();
        final semantics = tester.ensureSemantics();
        try {
          await tester.pump();
          expect(find.bySemanticsLabel('Pass remote'), findsOneWidget);
          expect(
            tester.getSize(find.byTooltip('Pass remote')).height,
            greaterThanOrEqualTo(48),
          );
        } finally {
          semantics.dispose();
        }
      }
      room(tester).chatInput.text = 'A long message ' * 25;
      room(tester).onSend();
      await tester.pump(const Duration(seconds: 11));
      await tester.tap(find.byTooltip('Review messages'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(
        find.widgetWithText(TextButton, 'Restore draft'),
      );
      await tester.tap(find.widgetWithText(TextButton, 'Restore draft'));
      await tester.pumpAndSettle();
      room(tester).onPassRemote();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Pass').hitTestable(),
        80,
        scrollable: find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Pass'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.textContaining('Waiting for confirmation').hitTestable(),
        -80,
        scrollable: find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        ),
      );
      expect(tester.takeException(), isNull);
      await dispose(tester);
    });
  }

  testWidgets(
    'another account with identical text cannot hide an uncertain send',
    (tester) async {
      await mount(tester);
      await send(tester, 'Same text');
      client.incoming.add(
        const ChatReceived(
          ChatMessage(
            id: 'other',
            from: _Client.guest,
            text: 'Same text',
            at: 0,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 11));
      expect(find.byTooltip('Review messages'), findsOneWidget);
      await dispose(tester);
    },
  );

  testWidgets(
    'disconnect preserves the submitted text without replacing new edits',
    (tester) async {
      await mount(tester);
      await send(tester, 'Before disconnect');
      room(tester).chatInput.text = 'New text';
      client.report(ConnectionStatus.reconnecting);
      await tester.pump();
      expect(find.byTooltip('Review messages'), findsOneWidget);
      expect(room(tester).chatInput.text, 'New text');
      client.report(ConnectionStatus.connected);
      client.welcome();
      await tester.pump(const Duration(seconds: 11));
      expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(1));
      expect(room(tester).chatInput.text, 'New text');
      await dispose(tester);
    },
  );

  testWidgets(
    'a rejection is displayed once rather than on later room updates',
    (tester) async {
      await mount(tester);
      client.incoming.add(
        const ServerError(ErrorCodes.badMessage, 'private server detail'),
      );
      await tester.pump();
      expect(
        find.text('That room request was rejected. Try again.'),
        findsOneWidget,
      );
      ScaffoldMessenger.of(tester.element(find.byType(RoomView)))
          .hideCurrentSnackBar();
      await tester.pumpAndSettle();
      client.incoming.add(
        const MembersUpdate([_Client.me, _Client.guest], host: 'me'),
      );
      await tester.pump();
      expect(find.byType(SnackBar), findsNothing);
      await dispose(tester);
    },
  );

  testWidgets(
    'handover waits for membership confirmation and blocks duplicate taps',
    (tester) async {
      await mount(tester);
      await tester.tap(find.text('Pass remote'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pass'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Pass playback remote'), findsOneWidget);
      expect(find.textContaining('Waiting for confirmation'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Pass'))
            .onPressed,
        isNull,
      );
      expect(client.sent.where((m) => m['t'] == 'host'), [
        Outgoing.handOver('guest'),
      ]);
      client.incoming.add(
        const MembersUpdate([_Client.me, _Client.guest], host: 'guest'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Pass playback remote'), findsNothing);
      expect(room(tester).session.hostId, 'guest');
      await dispose(tester);
    },
  );

  for (final failure in ['disconnect', 'departure', 'timeout', 'rejection']) {
    testWidgets('handover stays unconfirmed after $failure', (tester) async {
      await mount(tester);
      await tester.tap(find.text('Pass remote'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pass'));
      await tester.pump();
      switch (failure) {
        case 'disconnect':
          client.report(ConnectionStatus.reconnecting);
        case 'departure':
          client.incoming.add(const MembersUpdate([_Client.me], host: 'me'));
        case 'timeout':
          await tester.pump(const Duration(seconds: 11));
        case 'rejection':
          client.incoming.add(
            const ServerError(ErrorCodes.notHost, 'private server detail'),
          );
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Pass playback remote'), findsOneWidget);
      expect(find.textContaining('not confirmed'), findsOneWidget);
      expect(room(tester).session.hostId, 'me');
      expect(find.textContaining('private server detail'), findsNothing);
      expect(client.sent.where((m) => m['t'] == 'host'), hasLength(1));
      await dispose(tester);
    });
  }

  testWidgets('handover cannot send while waiting for a fresh welcome', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.text('Pass remote'));
    await tester.pumpAndSettle();
    client.report(ConnectionStatus.reconnecting);
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Pass'))
          .onPressed,
      isNull,
    );
    expect(client.sent.where((m) => m['t'] == 'host'), isEmpty);
    await dispose(tester);
  });

  for (final interruption in ['timeout', 'disconnect']) {
    testWidgets(
      'late confirmation after $interruption clears the stale handover notice',
      (tester) async {
        await mount(tester);
        room(tester).onPassRemote();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Pass'));
        await tester.pump();
        if (interruption == 'timeout') {
          await tester.pump(const Duration(seconds: 11));
        } else {
          client.report(ConnectionStatus.reconnecting);
          await tester.pump();
        }
        expect(find.textContaining('not confirmed'), findsOneWidget);
        if (interruption == 'disconnect') {
          client.report(ConnectionStatus.connected);
          client.welcome(host: 'guest');
        } else {
          client.incoming.add(
            const MembersUpdate([_Client.me, _Client.guest], host: 'guest'),
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('Pass playback remote'), findsOneWidget);
        expect(find.textContaining('not confirmed'), findsNothing);
        expect(find.textContaining('Waiting for confirmation'), findsNothing);
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text('Guest'),
              matching: find.byType(Row),
            ),
            matching: find.text('Has the remote now'),
          ),
          findsOneWidget,
        );
        expect(client.sent.where((m) => m['t'] == 'host'), hasLength(1));
        await dispose(tester);
      },
    );
  }

  testWidgets(
    'a confirmation cannot close a covering route or leave stale pending text',
    (tester) async {
      await mount(tester);
      room(tester).onPassRemote();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pass'));
      await tester.pump();
      final sheetContext = tester.element(find.text('Pass playback remote'));
      unawaited(
        showDialog<void>(
          context: sheetContext,
          builder: (context) => AlertDialog(
            title: const Text('Keep this dialog'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close cover'),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      client.incoming.add(
        const MembersUpdate([_Client.me, _Client.guest], host: 'guest'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Keep this dialog'), findsOneWidget);
      await tester.tap(find.text('Close cover'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 11));
      expect(find.text('Pass playback remote'), findsOneWidget);
      expect(find.textContaining('not confirmed'), findsNothing);
      expect(find.textContaining('Waiting for confirmation'), findsNothing);
      await dispose(tester);
    },
  );

  testWidgets('a queued older confirmation cannot close a newer transfer', (
    tester,
  ) async {
    await mount(tester);
    const third = Member(id: 'third', name: 'Third');
    client.incoming.add(
      const MembersUpdate([_Client.me, _Client.guest, third], host: 'me'),
    );
    room(tester).onPassRemote();
    await tester.pumpAndSettle();
    final thirdTile = find.ancestor(
      of: find.text('Third'),
      matching: find.byType(Row),
    );
    final passThird = tester
        .widget<FilledButton>(
          find.descendant(
            of: thirdTile,
            matching: find.widgetWithText(FilledButton, 'Pass'),
          ),
        )
        .onPressed!;
    Future<void> passTo(String name) async {
      final tile = find.ancestor(
        of: find.text(name),
        matching: find.byType(Row),
      );
      await tester.tap(
        find.descendant(
          of: tile,
          matching: find.widgetWithText(FilledButton, 'Pass'),
        ),
      );
      await tester.pump();
    }

    await passTo('Guest');
    // Queue the first close, then restore the host and start a new transfer
    // before its frame callback gets a chance to run.
    client.incoming.add(
      const MembersUpdate([_Client.me, _Client.guest, third], host: 'guest'),
    );
    client.incoming.add(
      const MembersUpdate([_Client.me, _Client.guest, third], host: 'me'),
    );
    passThird();
    client.incoming.add(
      const MembersUpdate([_Client.me, _Client.guest, third], host: 'guest'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pass playback remote'), findsOneWidget);
    expect(client.sent.where((m) => m['t'] == 'host'), [
      Outgoing.handOver('guest'),
      Outgoing.handOver('third'),
    ]);
    client.incoming.add(
      const MembersUpdate([_Client.me, _Client.guest, third], host: 'third'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pass playback remote'), findsOneWidget);
    expect(find.textContaining('not confirmed'), findsNothing);
    await dispose(tester);
  });

  testWidgets(
    'identical text from a second socket on the same account is transcript evidence only',
    (tester) async {
      await mount(tester);
      final otherSocket = _Client();
      addTearDown(otherSocket.close);
      await send(tester, 'Same account text');
      room(tester).chatInput.text = 'A newer draft';
      otherSocket.send(Outgoing.chat('Same account text'));
      client.incoming.add(
        const ChatReceived(
          ChatMessage(
            id: 'other-socket',
            from: _Client.me,
            text: 'Same account text',
            at: 0,
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 11));
      expect(find.byTooltip('Review messages'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('Delivered'), findsNothing);
      expect(room(tester).chatInput.text, 'A newer draft');
      expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(1));
      expect(otherSocket.sent.where((m) => m['t'] == 'chat'), hasLength(1));
      await dispose(tester);
    },
  );
}
