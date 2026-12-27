import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/friends/friends_screen.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

ApiClient _api({Completer<http.Response>? lookup, List<String>? paths}) =>
    ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient((request) async {
        paths?.add(request.url.path);
        if (request.url.path == '/api/friends') {
          return http.Response('{"code":"TESTER","friends":[]}', 200);
        }
        return lookup?.future ?? http.Response('missing', 404);
      }),
    );

Widget _home(ApiClient api) => HomeScreen(
  api: api,
  userName: 'Tester',
  isGuest: false,
  onManageApps: () {},
);

void main() {
  test('collision cues remain unique after reorder and restart', () async {
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Movie night',
      'HGFEDCBA': 'Movie night',
      'K7Q2MXAB': 'Blue Pine · Movie night',
      'P3ZD8ABC': 'Pine · Blue Pine · Movie night',
      'OTHERONE': 'New party',
      'ORDINARY': 'Ordinary room',
    });
    Map<String, String> labels(AppPrefs p) => {
      for (final room in p.recentRooms) room.code: p.recentRoomLabel(room),
    };
    final before = labels(prefs);
    expect(before.values.toSet(), hasLength(6));
    expect(before['K7Q2MXAB'], 'Blue Pine · Movie night');
    expect(before['P3ZD8ABC'], 'Pine · Blue Pine · Movie night');
    expect(before['ORDINARY'], 'Ordinary room');
    expect(before['OTHERONE'], isNot('New party'));
    await prefs.rememberRoom('HGFEDCBA', 'Movie night');
    expect(labels(prefs), before);
    final restarted = AppPrefs(await SharedPreferences.getInstance());
    await restarted.bindAccount('account-a');
    expect(labels(restarted), before);
  });

  testWidgets('known matching room keeps its cue in preview and active room', (
    tester,
  ) async {
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Movie night',
      'K7Q2MXAB': 'Movie night',
    });
    final label = prefs.recentRoomLabel(
      prefs.recentRooms.singleWhere((room) => room.code == 'K7Q2MXAB'),
    );
    expect(label, isNot('Movie night'));
    final api = fakeApi();
    for (final (code, title, expected) in [
      ('K7Q2MXAB', 'Movie night', label),
      ('K7Q2MXAB', 'Renamed room', 'Renamed room'),
      ('UNKNOWN1', 'Movie night', 'Movie night'),
    ]) {
      await tester.pumpWidget(
        app(
          prefs,
          JoinPartyScreen(
            key: ValueKey((code, title)),
            api: api,
            party: PartyInfo(id: code, title: title, hostUserId: 'host'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
      if (expected != label) expect(find.text(label), findsNothing);
    }
    final session = FakeSession();
    final health = ValueNotifier(SyncHealth.ok);
    final chat = TextEditingController();
    final video = TextEditingController();
    Future<void> showRoom(String title) async {
      await tester.pumpWidget(
        app(
          prefs,
          RoomView(
            title: title,
            app: StreamingApp.youtube,
            session: session,
            player: const SizedBox(height: 100),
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
      await tester.pump();
    }

    await showRoom('Movie night');
    expect(find.text(label), findsOneWidget);
    await showRoom('Renamed room');
    expect(find.text('Renamed room'), findsOneWidget);
    expect(find.text(label), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    health.dispose();
    chat.dispose();
    video.dispose();
    session.dispose();
  });

  testWidgets('Tab exposes focus on the matching Forget between Join buttons', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Movie night',
      'HGFEDCBA': 'Movie night',
    });
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: FriendsScreen(api: _api(), userName: 'Tester'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    void checkFocus(String label) {
      final data = tester
          .getSemantics(find.bySemanticsLabel(label))
          .getSemanticsData();
      expect(data.flagsCollection.isFocused, Tristate.isTrue, reason: label);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
    }

    Focus.of(tester.element(find.text('Join').first)).requestFocus();
    await tester.pumpAndSettle();
    checkFocus('Join Blue Pine · Movie night');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    checkFocus('Forget Blue Pine · Movie night');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    checkFocus('Join Gold Pine · Movie night');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    checkFocus('Forget Gold Pine · Movie night');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Forget Gold Pine · Movie night?'), findsOneWidget);
  });

  testWidgets('each Forget destination is a separate semantic button', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = const Size(1000, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final prefs = await testRecentRooms({
        'ABCDEFGH': 'Movie night',
        'HGFEDCBA': 'Movie night',
        'K7Q2MXAB': 'Unique room',
      });
      await tester.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: FriendsScreen(api: _api(), userName: 'Tester'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      void activate(SemanticsNode node) => tester
          .binding
          .renderViews
          .single
          .owner!
          .semanticsOwner!
          .performAction(node.id, SemanticsAction.tap);

      for (final label in [
        'Blue Pine · Movie night',
        'Gold Pine · Movie night',
        'Unique room',
      ]) {
        final action = find.bySemanticsLabel('Forget $label');
        expect(action, findsOneWidget);
        final forget = tester.getSemantics(action);
        final data = forget.getSemanticsData();
        expect(data.label, 'Forget $label');
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        final join = tester.getSemantics(find.bySemanticsLabel('Join $label'));
        expect(forget.id, isNot(join.id));
        activate(forget);
        await tester.pumpAndSettle();
        expect(find.text('Forget $label?'), findsOneWidget);
        expect(find.textContaining('on this phone'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Keep'));
        await tester.pumpAndSettle();
      }

      activate(
        tester.getSemantics(
          find.bySemanticsLabel('Forget Gold Pine · Movie night'),
        ),
      );
      await tester.pumpAndSettle();
      activate(tester.getSemantics(find.widgetWithText(TextButton, 'Forget')));
      await tester.pumpAndSettle();
      expect(prefs.recentRooms.map((room) => room.code), [
        'ABCDEFGH',
        'K7Q2MXAB',
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('named cues match across screens after reorder and restart', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Movie night',
      'HGFEDCBA': 'Movie night',
      'K7Q2MXAB': 'Unique room',
    });
    // These two codes collide on their first cue; both must stay identifiable.
    const choices = ['Blue Pine · Movie night', 'Gold Pine · Movie night'];
    final paths = <String>[];
    final api = _api(paths: paths);
    await tester.pumpWidget(app(prefs, Scaffold(body: _home(api))));
    for (final label in choices) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    expect(find.textContaining('ABCDEFGH'), findsNothing);
    expect(find.textContaining('HGFEDCBA'), findsNothing);
    await tester.tap(find.text(choices.first));
    await tester.pumpAndSettle();
    expect(find.text('No room with that code'), findsOneWidget);
    await prefs.rememberRoom('HGFEDCBA', 'Movie night');
    await tester.pumpAndSettle();
    for (final label in choices) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    await tester.tap(find.text(choices.first));
    await tester.pumpAndSettle();
    expect(paths, ['/api/parties/ABCDEFGH', '/api/parties/ABCDEFGH']);
    final restarted = AppPrefs(await SharedPreferences.getInstance());
    await restarted.bindAccount('account-a');
    await tester.pumpWidget(app(restarted, Scaffold(body: _home(api))));
    for (final label in choices) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    await tester.pumpWidget(
      app(
        restarted,
        Scaffold(
          body: FriendsScreen(api: api, userName: 'Tester'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in choices) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Unique room'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets('forget is local, cancels lookup and updates Home', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testRecentRooms({'ABCDEFGH': 'Movie night'});
    final lookup = Completer<http.Response>();
    final paths = <String>[];
    final api = _api(lookup: lookup, paths: paths);
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: FriendsScreen(api: api, userName: 'Tester'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Join'));
    await tester.pump();
    await tester.tap(find.byTooltip('Forget Movie night'));
    await tester.pumpAndSettle();
    expect(find.text('Forget Movie night?'), findsOneWidget);
    expect(find.textContaining('on this phone'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Forget'));
    await tester.pumpAndSettle();
    expect(prefs.recentRooms, isEmpty);
    lookup.complete(
      http.Response(
        jsonEncode({
          'id': 'ABCDEFGH',
          'title': 'Movie night',
          'hostUserId': 'host',
        }),
        200,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(paths, ['/api/friends', '/api/parties/ABCDEFGH']);
    await tester.pumpWidget(app(prefs, Scaffold(body: _home(api))));
    await tester.pumpAndSettle();
    expect(find.text('Recent rooms'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('old forget confirmation cannot remove the new account history', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testRecentRooms({'ABCDEFGH': 'Movie night'});
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: FriendsScreen(api: _api(), userName: 'Tester'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Forget Movie night'));
    await tester.pumpAndSettle();
    final staleForget = tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Forget'))
        .onPressed!;
    await prefs.bindAccount('account-b');
    await prefs.rememberRoom('ABCDEFGH', 'New account room');
    await tester.pumpAndSettle();
    expect(find.textContaining('Movie night'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Forget'), findsNothing);
    staleForget();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Close'));
    await tester.pumpAndSettle();
    expect(prefs.recentRooms.single.title, 'New account room');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'forget and join remain reachable on a narrow phone at large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        app(
          await testRecentRooms({'ABCDEFGH': 'Movie night with our friends'}),
          Scaffold(
            body: FriendsScreen(api: _api(), userName: 'Tester'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final forget = find.byTooltip('Forget Movie night with our friends');
      await tester.scrollUntilVisible(
        forget,
        160,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(forget.hitTestable(), findsOneWidget);
      final rect = tester.getRect(forget);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
      await tester.tap(forget);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Keep'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Join'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
