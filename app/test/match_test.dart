import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/companion.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/match_panel.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/spoiler_guard.dart';
import 'package:watch_party/party/tv_mode.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

const _live = 'hs:live-1';
const _ann = Member(id: 'ann', name: 'Ann');
const _bob = Member(id: 'bob', name: 'Bob');
const _me = Member(id: 'me', name: 'Kabir');

PlaybackState _state([String mediaId = _live, int version = 1]) =>
    PlaybackState(
      mediaId: mediaId,
      mediaTitle: 'Mumbai v Chennai',
      playing: false,
      position: 0,
      refTime: 0,
      rate: 1,
      version: version,
    );

/// A client the test speaks through, on the test's own clock.
class _Client extends PartyClient {
  _Client(this._now) : super(uri: () async => Uri.parse('ws://test'));
  final int Function() _now;
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final states = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => states.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  void start() {}
  @override
  int serverNow() => _now();
  @override
  bool send(Map<String, Object?> message) {
    sent.add(message);
    return true;
  }
}

class _Session extends FakeSession {
  final asked = <Map<String, Object?>>[];
  @override
  void sendRaw(Map<String, Object?> message) => asked.add(message);
}

void main() {
  test('a wait covers the gap and a margin, never the other way', () {
    expect(spoilerWait(20, 5), 17);
    expect(spoilerWait(5, 20), 0);
    expect(spoilerWait(5, 5), 0);
    expect(spoilerWait(5.9, 5), 0);
    // Someone who never said could be first of all.
    expect(spoilerWait(20, null), 22);
    expect(spoilerWait(null, 0), 0);
  });

  test('a live match id is an ordinary companion id to older apps', () {
    final id = CompanionApp.forAppId('jiohotstar')!.liveIdFor(nowMs: 1000);
    expect(id, 'hs:live-rs');
    expect(isLiveMatch(id), isTrue);
    expect(isCompanionId(id), isTrue);
    for (final other in [null, 'hs:q-live-1', 'live-abcdefg', 'zz:q-1']) {
      expect(isLiveMatch(other), isFalse);
    }
  });

  group('session', () {
    late _Client client;
    late PartySession session;
    late List<String> reactions;

    Future<void> open(WidgetTester tester, {bool matches = true}) async {
      final start = tester.binding.clock.now().millisecondsSinceEpoch;
      client = _Client(
        () => tester.binding.clock.now().millisecondsSinceEpoch - start,
      );
      session = PartySession('K7Q2MXAB', client);
      client.states.add(ConnectionStatus.connected);
      client.incoming.add(
        Welcome(
          you: _me,
          host: 'ann',
          state: _state(),
          members: const [_ann, _bob, _me],
          matches: matches,
          serverNow: 0,
        ),
      );
      reactions = [];
      session.reactions.listen((r) => reactions.add(r.emoji));
    }

    void delays(Map<String, double> all) =>
        client.incoming.add(MatchUpdate(delays: all));
    void chat(Member from, String text) => client.incoming.add(
      ChatReceived(
        ChatMessage(
          id: '${from.id}-$text',
          from: from,
          text: text,
          at: client.serverNow(),
        ),
      ),
    );
    List<String> shown() => [for (final m in session.chat) m.text];

    testWidgets('holds chat and reactions from people ahead', (tester) async {
      await open(tester);
      delays({'ann': 0, 'bob': 25, 'me': 10});
      chat(_ann, 'OUT!');
      client.incoming.add(
        const ReactionReceived(from: 'ann', emoji: '🔥', at: 0),
      );
      chat(_bob, 'what a start');
      chat(_me, 'hello');
      await tester.pump();
      expect(shown(), ['what a start', 'hello']);
      expect(session.longestWait, 12);

      await tester.pump(const Duration(milliseconds: 11900));
      expect(shown(), hasLength(2));
      expect(reactions, isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      expect(shown().last, 'OUT!');
      // It lands as the newest line, not above what was read since.
      expect(session.chat.last.at, 12000);
      expect(reactions, ['🔥']);
      session.dispose();
    });

    testWidgets('replayed chat waits only for what is left of the gap', (
      tester,
    ) async {
      await open(tester);
      // This phone's own clock is a minute behind the server's.
      const server = 60000;
      client.incoming.add(
        Welcome(
          you: _me,
          host: 'ann',
          state: _state(),
          members: const [_ann, _bob, _me],
          matches: true,
          chatSince: 0,
          serverNow: server,
        ),
      );
      delays({'ann': 0, 'bob': 0, 'me': 10});
      ChatMessage said(String text, int at) =>
          ChatMessage(id: text, from: _ann, text: text, at: at);
      client.incoming.add(
        MissedChat([
          said('Toss won', server - 30000),
          said('OUT!', server - 4000),
        ]),
      );
      expect(shown(), ['Toss won']);
      expect(session.chat.single.at, server - 30000);
      await tester.pump(const Duration(milliseconds: 7900));
      expect(shown(), ['Toss won']);
      await tester.pump(const Duration(milliseconds: 200));
      expect(shown(), ['Toss won', 'OUT!']);
      session.dispose();
    });

    testWidgets('a new delay moves what is already waiting', (tester) async {
      await open(tester);
      delays({'ann': 0, 'me': 60});
      chat(_ann, 'SIX');
      await tester.pump(const Duration(seconds: 5));
      delays({'ann': 0, 'me': 8});
      expect(shown(), isEmpty);
      await tester.pump(const Duration(seconds: 5));
      expect(shown(), ['SIX']);

      delays({'ann': 0, 'me': 60});
      chat(_ann, 'one more');
      // Leaving the match for a film lets everything through.
      client.incoming.add(StateUpdate(_state('hs:q-1', 2), by: 'ann'));
      expect(shown(), ['SIX', 'one more']);
      expect(session.isMatch, isFalse);
      session.dispose();
    });

    testWidgets('blocking drops a held message; closing drops them all', (
      tester,
    ) async {
      await open(tester);
      delays({'me': 10});
      chat(_ann, 'one');
      chat(_bob, 'two');
      session.hidePeople({'ann'});
      await tester.pump(const Duration(seconds: 13));
      expect(shown(), ['two']);
      chat(_bob, 'three');
      session.dispose();
      // The test fails here if a timer were left behind.
    });

    testWidgets('an older server leaves an ordinary room', (tester) async {
      await open(tester, matches: false);
      delays({'me': 10});
      chat(_ann, 'hi');
      expect(shown(), ['hi']);
      expect(session.isMatch, isFalse);
      session.setMyDelay(4);
      expect(client.sent, isEmpty);
      session.dispose();
    });

    test('parses a match update', () {
      final m =
          ServerMessage.fromJson({
                't': 'match',
                'delays': {'ann': 3, 'me': 4.5},
                'line': {
                  'id': 'l1',
                  'over': 15,
                  'by': 'ann',
                  'until': 99,
                  'tapped': ['ann'],
                },
              })!
              as MatchUpdate;
      expect(m.delays, {'ann': 3.0, 'me': 4.5});
      expect(m.line!.over, 15);
      expect(m.line!.tapped, {'ann'});
      expect(Outgoing.matchDelay(null), {
        't': 'match',
        'op': 'delay',
        's': null,
      });
      expect(Outgoing.lineUpTap('l1', 5), {
        't': 'match',
        'op': 'tap',
        'id': 'l1',
        'at': 5,
      });
    });
  });

  group('panel', () {
    late _Session session;
    setUp(() => session = _Session());
    tearDown(() => session.dispose());

    LineUp line({Set<String> tapped = const {}, String by = 'ann'}) => LineUp(
      id: 'l1',
      over: 15,
      by: by,
      until: DateTime.now().millisecondsSinceEpoch + 600000,
      tapped: tapped,
    );

    void show(
      MatchUpdate match, {
      List<Member> members = const [_ann, _bob, _me],
      List<VoicePeer> voice = const [],
    }) {
      session.fakeMatch = match;
      session.show(
        members: members,
        me: _me,
        host: 'ann',
        state: _state(),
        voice: voice,
      );
    }

    Future<void> pump(WidgetTester tester, {String place = 'phone'}) async {
      final prefs = await testPrefs({'watch_place': place});
      await tester.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: SingleChildScrollView(child: MatchPanel(session: session)),
          ),
        ),
      );
    }

    Future<void> close(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox.shrink());

    testWidgets('steps are sent once, after the last tap', (tester) async {
      show(const MatchUpdate(delays: {'ann': 0}));
      await pump(tester);
      expect(find.text('Not set'), findsOneWidget);
      expect(find.text('Ann · First'), findsOneWidget);
      expect(find.text('Bob · Not set'), findsOneWidget);
      await tester.tap(find.text('+10'));
      await tester.tap(find.text('+1'));
      await tester.pump();
      expect(find.text('11s behind'), findsOneWidget);
      expect(session.asked, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(session.asked, [Outgoing.matchDelay(11)]);
      // Another person's update must not undo the number before it's confirmed.
      show(const MatchUpdate(delays: {'ann': 0, 'bob': 2}));
      await tester.pump();
      expect(find.text('11s behind'), findsOneWidget);
      show(const MatchUpdate(delays: {'ann': 0, 'bob': 2, 'me': 11}));
      await tester.pump();
      expect(find.textContaining('up to 13 seconds'), findsOneWidget);
      // The steps stay while they're in use, then make room for the chat.
      expect(find.byType(TimeSteps), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(find.byType(TimeSteps), findsNothing);
      expect(find.text('Line up screens'), findsNothing);
      await tester.tap(find.text('Change'));
      await tester.pump();
      expect(find.text('Line up screens'), findsOneWidget);
      await close(tester);
    });

    testWidgets('lines up on a chosen over', (tester) async {
      show(const MatchUpdate());
      await pump(tester);
      await tester.tap(find.text('Line up screens'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Later over'));
      await tester.pump();
      expect(find.text('Over 2'), findsOneWidget);
      await tester.tap(find.text('Ask everyone to tap'));
      await tester.pumpAndSettle();
      expect(session.asked, [Outgoing.lineUp(2)]);

      show(MatchUpdate(line: line()));
      await tester.pump();
      expect(find.text('Over 15, first ball'), findsOneWidget);
      // Someone else started it and isn't ours to cancel.
      expect(find.text('Cancel'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('line-up-tap')));
      await tester.pump();
      expect(session.asked.last, containsPair('op', 'tap'));
      expect(find.byKey(const ValueKey('line-up-tap')), findsNothing);
      expect(find.text('Got it. Still to tap: Ann, Bob'), findsOneWidget);
      await close(tester);
    });

    testWidgets('starting a line-up keeps the keyboard away', (tester) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      show(const MatchUpdate());
      final prefs = await testPrefs({'watch_place': 'phone'});
      await tester.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: ListView(
              children: [
                TextField(focusNode: focus),
                MatchPanel(session: session),
              ],
            ),
          ),
        ),
      );
      focus.requestFocus();
      await tester.pump();
      expect(focus.hasFocus, isTrue);
      await tester.tap(find.text('Line up screens'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask everyone to tap'));
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isFalse);
      await close(tester);
    });

    testWidgets('the bar over the keyboard takes one tap, then goes', (
      tester,
    ) async {
      final button = find.byKey(const ValueKey('line-up-bar-tap'));
      show(const MatchUpdate());
      await tester.pumpWidget(
        app(await testPrefs(), Scaffold(body: LineUpBar(session: session))),
      );
      expect(button, findsNothing);
      show(MatchUpdate(line: line()));
      await tester.pump();
      expect(find.text('Over 15, first ball'), findsOneWidget);
      await tester.tap(button);
      await tester.pump();
      expect(session.asked.single, containsPair('op', 'tap'));
      expect(button, findsNothing);
      await close(tester);
    });

    testWidgets('its starter can finish without everyone', (tester) async {
      show(
        MatchUpdate(
          line: line(by: 'me', tapped: {'me', 'ann'}),
        ),
      );
      await pump(tester);
      expect(find.text('Got it. Still to tap: Bob'), findsOneWidget);
      await tester.tap(find.text('Finish without them'));
      expect(session.asked, [Outgoing.lineUpStop('l1')]);
      await close(tester);
    });

    testWidgets('warns about voice only when someone audible is ahead', (
      tester,
    ) async {
      const voice = [
        VoicePeer(
          conn: 'c1',
          userId: 'ann',
          sessionId: 's1',
          track: 'mic',
          muted: false,
        ),
      ];
      show(const MatchUpdate(delays: {'ann': 0, 'me': 9}), voice: voice);
      await pump(tester);
      expect(find.textContaining('Voice is live. Ann may'), findsOneWidget);
      show(const MatchUpdate(delays: {'ann': 9, 'me': 0}), voice: voice);
      await tester.pump();
      expect(find.textContaining('Voice is live'), findsNothing);
      await close(tester);
    });

    testWidgets('alone there is nobody to line up with', (tester) async {
      show(const MatchUpdate(), members: const [_me]);
      await pump(tester, place: 'tv');
      expect(find.text('Open JioHotstar'), findsNothing);
      expect(find.text('You can line up once a friend joins.'), findsOneWidget);
      await tester.tap(find.text('Line up screens'));
      await tester.pumpAndSettle();
      expect(find.text('Ask everyone to tap'), findsNothing);
      await close(tester);
    });

    testWidgets('asks where you watch', (tester) async {
      show(const MatchUpdate());
      await pump(tester, place: '');
      expect(find.byType(WatchPlacePrompt), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'TV'));
      await tester.pump();
      expect(find.byType(WatchPlacePrompt), findsNothing);
      expect((await AppPrefs.load()).watchPlace, WatchPlace.tv);
      await close(tester);
    });
  });

  testWidgets('the create screen turns a title into a match', (tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: fakeApi())));
    expect(find.text('Live match'), findsNothing);
    await tester.tap(find.text('JioHotstar'));
    await tester.pump();
    expect(find.text('JioHotstar link (optional)'), findsOneWidget);
    await tester.tap(find.text('Live match'));
    await tester.pumpAndSettle();
    expect(find.text('Which match?'), findsOneWidget);
    expect(find.text('JioHotstar link (optional)'), findsNothing);
    await tester.tap(find.text('Launch watch room'));
    await tester.pump();
    expect(find.text('Add the match you’re watching.'), findsOneWidget);
    // Netflix has its own title editor and no live switch.
    await tester.tap(find.text('Netflix'));
    await tester.pumpAndSettle();
    expect(find.text('Live match'), findsNothing);
    expect(find.byType(CompanionPanel), findsNothing);
  });
}
