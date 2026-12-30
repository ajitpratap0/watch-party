import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/theme/syncroom.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

class _Destination extends NavigatorObserver {
  PartyScreen? room;

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute is MaterialPageRoute<void>) {
      room = newRoute.builder(navigator!.context) as PartyScreen;
    }
  }
}

Finder _field(String name) => find.byKey(ValueKey('$name-netflix'));

String _value(WidgetTester tester, String name) =>
    tester.widget<GlassField>(_field(name)).controller.text;

http.Response _created() => http.Response(
  '{"id":"ABCDEFGH","title":"Watch party","hostUserId":"me","appId":"netflix"}',
  201,
);

void main() {
  late AppPrefs prefs;
  late ApiClient api;
  late List<http.Request> requests;
  late Future<http.Response> Function() respond;

  Future<void> mount(
    WidgetTester tester, {
    String ref = '80100172',
    _Destination? observer,
  }) async {
    prefs = await testPrefs();
    await prefs.bindAccount('me');
    requests = [];
    respond = () async => _created();
    api = ApiClient(
      token: () async => 'token',
      base: Uri.parse('https://rooms.example'),
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path != '/api/parties') return http.Response('{}', 404);
        return respond();
      }),
    );
    await tester.pumpWidget(
      PrefsScope(
        prefs: prefs,
        child: MaterialApp(
          theme: SyncRoom.dark(),
          navigatorObservers: [?observer],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        CreatePartyScreen(api: api, sharedNetflixRef: ref),
                  ),
                ),
                child: const Text('Open draft'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('Open draft'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a shared link can be edited and canceled without creating a room',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568) * 3;
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester, ref: '00001');
      await open(tester);
      expect(find.text('Netflix link').hitTestable(), findsOneWidget);
      expect(_value(tester, 'link'), 'https://www.netflix.com/title/00001');
      for (final field in ['title', 'episode', 'position']) {
        expect(_value(tester, field), isEmpty);
      }
      await tester.tap(find.text('Launch watch room'));
      await tester.pumpAndSettle();
      expect(find.text('Add what you’re watching on Netflix.'), findsOneWidget);
      await tester.ensureVisible(_field('link'));
      await tester.enterText(_field('link'), '');
      await tester.pump();
      expect(
        find.text('No link? Everyone can search by title on Netflix.'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Open draft'), findsOneWidget);
      expect(requests, isEmpty);
      expect(prefs.recentRooms, isEmpty);
      expect(prefs.pendingCreation.restore(api.base), isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rejects raw shares, whitespace, non-ASCII digits and out-of-range IDs',
    (tester) async {
      for (final input in [
        '',
        '1234',
        '1234567890123',
        '１２３４５',
        '12345\n',
        ' 12345',
        '12345?a=b',
        'https://www.netflix.com/title/12345',
      ]) {
        await mount(tester, ref: input);
        await open(tester);
        expect(find.text('Netflix link'), findsNothing, reason: input);
        expect(find.byKey(const ValueKey('link-youtube')), findsOneWidget);
        await tester.tap(find.text('Netflix'));
        await tester.pumpAndSettle();
        expect(_value(tester, 'link'), isEmpty);
        expect(requests, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    },
  );

  testWidgets(
    'Launch uses the shared reference only after a title is supplied',
    (tester) async {
      final destination = _Destination();
      await mount(tester, observer: destination);
      await open(tester);
      await tester.enterText(_field('title'), 'Film night');
      await tester.pump();
      expect(requests, isEmpty);
      expect(destination.room, isNull);
      await tester.tap(find.text('Launch watch room'));
      // Observe navigation before the next frame mounts the platform player.
      await tester.idle();
      expect(jsonDecode(requests.single.body), {
        'title': 'Watch party',
        'appId': 'netflix',
        'chatOn': true,
        'voiceOn': true,
      });
      expect(destination.room?.initialVideoId, 'nf:80100172');
      expect(destination.room?.initialTitle, 'Film night');
      expect(destination.room?.initialPosition, 0);
      expect(prefs.pendingCreation.restore(api.base), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Invite before title keeps an identical pending retry separate and launch uses edited media',
    (tester) async {
      final destination = _Destination();
      await mount(tester, ref: '123456789012', observer: destination);
      final saved = await prefs.pendingCreation.begin(api.base, (
        'Watch party',
        'netflix',
        true,
        true,
      ));
      await open(tester);
      expect(find.text('Start fresh'), findsNothing);
      expect(
        _value(tester, 'link'),
        'https://www.netflix.com/title/123456789012',
      );
      expect(requests, isEmpty);

      respond = () async => http.Response('{}', 503);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      final key = requests.single.headers['idempotency-key'];
      expect(key, isNotNull);
      expect(key, isNot(saved));
      expect(prefs.pendingCreation.restore(api.base)?.key, saved);
      respond = () async => _created();
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsOneWidget);
      final posts = requests.where((r) => r.method == 'POST');
      expect(posts.map((r) => r.headers['idempotency-key']), [key, key]);
      for (final request in posts) {
        expect(jsonDecode(request.body), {
          'title': 'Watch party',
          'appId': 'netflix',
          'chatOn': true,
          'voiceOn': true,
        });
      }
      expect(prefs.pendingCreation.restore(api.base)?.key, saved);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      for (final (name, text) in [
        ('title', 'Dark'),
        ('episode', 'S2 E3'),
        ('link', 'https://www.netflix.com/watch/80100172?trackId=7'),
        ('position', '12:34'),
      ]) {
        await tester.ensureVisible(_field(name));
        await tester.enterText(_field(name), text);
        await tester.pump();
      }
      await tester.tap(find.text('Launch watch room'));
      // Observe navigation before the next frame mounts the platform player.
      await tester.idle();
      expect(destination.room?.app, StreamingApp.netflix);
      expect(destination.room?.initialVideoId, 'nf:80100172');
      expect(destination.room?.initialTitle, 'Dark · S2 E3');
      expect(destination.room?.initialPosition, 754);
      expect(posts, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'switching apps after an uncertain response keeps the saved retry and edits separate',
    (tester) async {
      await mount(tester);
      final saved = await prefs.pendingCreation.begin(api.base, (
        'Other',
        'prime',
        false,
        false,
      ));
      await open(tester);
      await tester.enterText(
        _field('link'),
        'https://www.netflix.com/title/123456',
      );
      respond = () async => http.Response('{}', 503);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      final firstKey = requests.single.headers['idempotency-key'];
      await tester.ensureVisible(find.text('Change app'));
      await tester.tap(find.text('Change app'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('YouTube'));
      await tester.tap(find.text('YouTube'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<GlassField>(find.byKey(const ValueKey('link-youtube')))
            .controller
            .text,
        isEmpty,
      );
      await tester.enterText(
        find.byKey(const ValueKey('link-youtube')),
        'abcdefghijk',
      );
      await tester.pumpAndSettle();
      expect(find.text('YouTube video selected.'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Image && w.image is NetworkImage),
        findsNothing,
        reason: 'No network thumbnail while drafting',
      );
      expect(requests, hasLength(1));
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(requests.last.headers['idempotency-key'], isNot(firstKey));
      expect(prefs.pendingCreation.restore(api.base)?.key, saved);
      await tester.ensureVisible(find.text('Netflix'));
      await tester.tap(find.text('Netflix'));
      await tester.pumpAndSettle();
      expect(_value(tester, 'link'), 'https://www.netflix.com/title/123456');
    },
  );

  testWidgets(
    'back during Invite never opens a late sheet over the previous route',
    (tester) async {
      await mount(tester);
      final saved = await prefs.pendingCreation.begin(api.base, (
        'Other',
        'prime',
        false,
        false,
      ));
      await open(tester);
      expect(_value(tester, 'link'), 'https://www.netflix.com/title/80100172');
      final response = Completer<http.Response>();
      respond = () => response.future;
      await tester.tap(find.text('Invite'));
      await tester.pump();
      expect(requests, hasLength(1));
      expect(prefs.pendingCreation.restore(api.base)?.key, saved);
      await tester.binding.handlePopRoute();
      response.complete(_created());
      await tester.pumpAndSettle();
      expect(find.text('Open draft'), findsOneWidget);
      expect(find.byType(InviteSheet), findsNothing);
      expect(prefs.pendingCreation.restore(api.base)?.key, saved);
    },
  );
}
