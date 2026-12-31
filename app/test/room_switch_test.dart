import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/open_room.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/room_flow.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';
import 'support/room.dart';

const roomA = 'AAAAAAAA';
const roomB = 'BBBBBBBB';

/// Links also carry tapped banners and notifications. Recent rooms and
/// friends share the lookup.
enum Way { link, lookup, code }

class _App {
  _App(this.tester);
  final WidgetTester tester;
  final log = RoomLog();
  final lookups = <String>[];
  final links = InviteLinks(const Stream<Uri>.empty());
  late final AppPrefs prefs;
  late final api = ApiClient(
    base: Uri.parse('http://test'),
    token: () async => 'test',
    httpClient: MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/voice') return http.Response('{"enabled":true}', 200);
      if (!path.startsWith('/api/parties/')) return http.Response('', 404);
      final code = path.split('/').last;
      lookups.add(code);
      return http.Response(
        jsonEncode({'id': code, 'title': code, 'hostUserId': 'host'}),
        200,
      );
    }),
  );

  Finder get rooms => find.byType(RoomView, skipOffstage: false);
  PartySession get session => tester.widget<RoomView>(rooms).session;
  Finder get join => find.text('Join watch room');
  BuildContext get top => tester.element(
    find.byType(Scaffold).hitTestable().evaluate().isEmpty
        ? find.text('Home')
        : find.byType(Scaffold).hitTestable().last,
  );

  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Starts the app and joins room A from a link.
  Future<void> start() async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(links.dispose);
    prefs = await testPrefs();
    await prefs.bindAccount('me');
    await tester.pumpWidget(
      app(
        prefs,
        RoomNavigator(
          log: log,
          observers: [links.navigatorObserver],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => InviteLinkJoiner(
              links: links,
              api: api,
              child: const Scaffold(body: Text('Home')),
            ),
          ),
        ),
      ),
    );
    await go(Way.link, roomA);
    await tester.tap(join);
    await settle();
    log.clients[roomA]!.welcome();
    await settle();
    expect(rooms, findsOneWidget);
    log.events.clear();
    lookups.clear();
  }

  Future<void> go(Way way, String code) async {
    switch (way) {
      case Way.link:
        links.open(code);
      case Way.lookup:
        unawaited(RoomFlow.join(top, api, code));
      case Way.code:
        unawaited(RoomFlow.askForCode(top, api));
        await settle();
        await tester.enterText(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(TextField),
          ),
          code,
        );
        await tester.testTextInput.receiveAction(TextInputAction.go);
    }
    await settle();
  }

  Future<void> finish() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  }
}

void main() {
  setUp(OpenRoom.stopWaiting);

  for (final way in Way.values) {
    testWidgets('joining another room by ${way.name} closes this one first', (
      tester,
    ) async {
      final app = _App(tester);
      await app.start();
      final voice = tester.widget<RoomView>(app.rooms).voice!;
      final closing = Completer<void>();
      app.log.closePlayer = () => closing.future;
      await app.go(way, roomB);
      expect(app.join, findsOneWidget);
      expect(app.log.events, isEmpty);

      await tester.tap(app.join);
      await app.settle();
      expect(app.log.events, ['$roomA left']);
      expect(() => voice.status.addListener(() {}), throwsFlutterError);
      expect(app.rooms, findsNothing);

      closing.complete();
      await app.settle();
      expect(app.log.events, [
        '$roomA left',
        '$roomA player closed',
        '$roomB opened',
      ]);
      app.log.clients[roomB]!.welcome();
      await app.settle();
      expect(app.session.code, roomB);

      // Back leads home, not to an empty page.
      Navigator.of(tester.element(app.rooms)).pop();
      await app.settle();
      expect(find.text('Home').hitTestable(), findsOneWidget);
      // The first link can be used again.
      await app.go(Way.link, roomA);
      expect(app.join, findsOneWidget);
      await app.finish();
    });

    testWidgets('asking by ${way.name} for the open room stays in it', (
      tester,
    ) async {
      final app = _App(tester);
      await app.start();
      final session = app.session;
      await app.go(way, roomA);
      expect(app.lookups, isEmpty);
      expect(app.join, findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      expect(app.session, same(session));
      expect(app.log.events, isEmpty);
      await app.finish();
    });
  }

  testWidgets('an invite for the open room returns to it from a preview', (
    tester,
  ) async {
    final app = _App(tester);
    await app.start();
    await app.go(Way.link, roomB);
    expect(app.join, findsOneWidget);
    await app.go(Way.link, roomA);
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(app.rooms.hitTestable(), findsOneWidget);
    expect(app.log.events, isEmpty);
    await app.finish();
  });

  testWidgets('cancelling a preview leaves the open room alone', (
    tester,
  ) async {
    final app = _App(tester);
    await app.start();
    final session = app.session;
    await app.go(Way.link, roomB);
    await tester.tap(find.byTooltip('Back').hitTestable());
    await app.settle();
    expect(app.session, same(session));
    expect(app.session.ready, isTrue);
    expect(app.log.events, isEmpty);
    await app.finish();
  });

  testWidgets('a room that is slow to close cannot block the next one', (
    tester,
  ) async {
    final app = _App(tester);
    await app.start();
    app.log.closePlayer = () => Completer<void>().future;
    await app.go(Way.link, roomB);
    await tester.tap(app.join);
    await app.settle();
    expect(app.log.events, ['$roomA left']);
    await tester.pump(const Duration(seconds: 3));
    await app.settle();
    expect(app.log.events, ['$roomA left', '$roomB opened']);
    await app.finish();
  });

  testWidgets('a newer invite also waits for the closing room', (tester) async {
    const roomC = 'CCCCCCCC';
    final app = _App(tester);
    await app.start();
    final closing = Completer<void>();
    app.log.closePlayer = () => closing.future;
    await app.go(Way.link, roomB);
    await tester.tap(app.join);
    await app.settle();
    await app.go(Way.link, roomC);
    await tester.tap(app.join.hitTestable());
    await app.settle();
    expect(app.log.events, ['$roomA left']);
    closing.complete();
    await app.settle();
    expect(app.log.events, [
      '$roomA left',
      '$roomA player closed',
      '$roomC opened',
    ]);
    // Neither the old room nor the earlier preview is left underneath.
    Navigator.of(tester.element(app.rooms)).pop();
    await app.settle();
    expect(find.text('Home').hitTestable(), findsOneWidget);
    await app.finish();
  });

  testWidgets('an account change while leaving opens no room', (tester) async {
    final app = _App(tester);
    await app.start();
    final closing = Completer<void>();
    app.log.closePlayer = () => closing.future;
    await app.go(Way.link, roomB);
    await tester.tap(app.join);
    await app.settle();
    await app.prefs.bindAccount('someone-else');
    closing.complete();
    await app.settle();
    expect(app.log.events, ['$roomA left', '$roomA player closed']);
    Navigator.of(tester.element(find.byType(JoinPartyScreen))).pop();
    await app.settle();
    expect(find.text('Home').hitTestable(), findsOneWidget);
    await app.finish();
  });
}
