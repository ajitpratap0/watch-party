import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/theme/syncroom.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

const _party = {'id': 'ABCDEFGH', 'title': 'Movie night', 'hostUserId': 'u1'};

/// Captures the destination contract before mounting platform video plugins.
class _Destination extends NavigatorObserver {
  PartyScreen? room;

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute is MaterialPageRoute<void>) {
      room = newRoute.builder(navigator!.context) as PartyScreen;
    }
  }
}

void main() {
  testWidgets('a compact phone fits room creation and an eight-letter invite', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: fakeApi())));
    expect(find.text('SonyLIV'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(
      app(
        prefs,
        JoinPartyScreen(
          api: fakeApi(),
          party: PartyInfo.fromJson({..._party, 'appId': 'prime'}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Room ABCDEFGH'), findsOneWidget);
    expect(find.text('Watching on Prime Video'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('room metadata defaults keep legacy rooms open', () {
    final party = PartyInfo.fromJson(_party);
    expect(party.appId, isNull);
    expect(party.chatOn, isTrue);
    expect(party.voiceOn, isTrue);
    expect(party.mediaId, isNull);
  });

  for (final field in ['chatOn', 'voiceOn']) {
    for (final value in [null, 'false', 0]) {
      test('rejects malformed $field value $value', () {
        expect(
          () => PartyInfo.fromJson({..._party, field: value}),
          throwsFormatException,
        );
      });
    }
  }

  test(
    'create sends settings and create/get parse settings plus live media',
    () async {
      final requests = <http.Request>[];
      final api = ApiClient(
        token: () async => 'token',
        httpClient: MockClient((req) async {
          requests.add(req);
          return http.Response(
            jsonEncode({
              ..._party,
              'appId': 'netflix',
              'chatOn': false,
              'voiceOn': false,
              'live': {
                'state': {'mediaId': 'nf:80100172'},
              },
            }),
            req.method == 'POST' ? 201 : 200,
          );
        }),
      );
      final created = await api.createParty(
        title: 'Movie night',
        appId: 'netflix',
        chatOn: false,
        voiceOn: false,
      );
      expect(jsonDecode(requests.single.body), {
        'title': 'Movie night',
        'appId': 'netflix',
        'chatOn': false,
        'voiceOn': false,
      });
      final joined = await api.getParty('abcdefgh');
      for (final party in [created, joined!]) {
        expect(party.appId, 'netflix');
        expect(party.chatOn, isFalse);
        expect(party.voiceOn, isFalse);
        expect(party.mediaId, 'nf:80100172');
      }
      await api.createParty();
      expect(jsonDecode(requests.last.body), {
        'appId': 'youtube',
        'chatOn': true,
        'voiceOn': true,
      });
    },
  );

  for (final (appId, mediaId, expected) in [
    ('netflix', null, 'Netflix'),
    ('youtube', null, 'YouTube'),
    ('unsupported', null, 'a newer app'),
    (null, null, null),
    ('netflix', 'dQw4w9WgXcQ', 'YouTube'),
    ('youtube', 'nf:80100172', 'Netflix'),
    ('netflix', 'unknown:movie', 'a newer app'),
  ]) {
    testWidgets('preview resolves $appId / $mediaId as $expected', (
      tester,
    ) async {
      final party = PartyInfo.fromJson({
        ..._party,
        'appId': appId,
        if (mediaId != null)
          'live': {
            'state': {'mediaId': mediaId},
          },
      });
      await tester.pumpWidget(
        app(await testPrefs(), JoinPartyScreen(api: fakeApi(), party: party)),
      );
      await tester.pumpAndSettle();
      if (expected == null) {
        expect(find.text('Waiting for the host’s selection'), findsOneWidget);
        expect(find.textContaining('YouTube'), findsNothing);
        expect(find.textContaining('Watching on'), findsNothing);
      } else {
        expect(find.text('Watching on $expected'), findsOneWidget);
      }
    });
  }

  for (final globalVoice in [false, true]) {
    for (final roomVoice in [false, true]) {
      testWidgets(
        'preview voice requires capability $globalVoice and room $roomVoice',
        (tester) async {
          await tester.pumpWidget(
            app(
              await testPrefs(),
              JoinPartyScreen(
                api: fakeApi({
                  'GET /api/voice': {'enabled': globalVoice},
                }),
                party: PartyInfo.fromJson({
                  ..._party,
                  'chatOn': false,
                  'voiceOn': roomVoice,
                }),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Voice is on in this room'),
            globalVoice && roomVoice ? findsOneWidget : findsNothing,
          );
          expect(find.text('Chat is off in this room'), findsOneWidget);
        },
      );
    }
  }

  Future<_Destination> mount(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final observer = _Destination();
    await tester.pumpWidget(
      PrefsScope(
        prefs: await testPrefs(),
        child: MaterialApp(
          theme: SyncRoom.dark(),
          navigatorObservers: [observer],
          home: child,
        ),
      ),
    );
    return observer;
  }

  testWidgets('join passes saved service and room modes to the room', (
    tester,
  ) async {
    final observer = await mount(
      tester,
      JoinPartyScreen(
        api: fakeApi(),
        party: PartyInfo.fromJson({
          ..._party,
          'appId': 'netflix',
          'chatOn': false,
          'voiceOn': false,
        }),
      ),
    );
    await tester.pumpAndSettle();
    tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed!();
    expect(observer.room?.app, StreamingApp.netflix);
    expect(observer.room?.chatOn, isFalse);
    expect(observer.room?.voiceOn, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'invite saves settings once; locks them and launch reuses the room',
    (tester) async {
      final bodies = <Map<String, dynamic>>[];
      final response = Completer<http.Response>();
      final api = ApiClient(
        token: () async => 'token',
        httpClient: MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/api/parties') {
            bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
            return response.future;
          }
          return http.Response('not found', 404);
        }),
      );
      final observer = await mount(tester, CreatePartyScreen(api: api));
      await tester.tap(find.text('Netflix'));
      await tester.pump();
      await tester.scrollUntilVisible(
        find.text('Live chat'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Live chat'));
      await tester.tap(find.text('Voice call'));
      await tester.pump();
      await tester.tap(find.text('Invite'));
      await tester.pump();
      final name = tester.widget<GlassField>(
        find.byWidgetPredicate((w) => w is GlassField && w.hint == 'Room name'),
      );
      expect(name.enabled, isFalse);
      await tester.scrollUntilVisible(
        find.text('SonyLIV'),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('Creating your room'), findsOneWidget);
      await tester.tap(find.text('SonyLIV'));
      await tester.pump();
      expect(find.text('Netflix link (optional)'), findsOneWidget);
      expect(bodies.single, {
        'title': 'Watch party',
        'appId': 'netflix',
        'chatOn': false,
        'voiceOn': false,
      });
      response.complete(
        http.Response(
          jsonEncode({
            ..._party,
            'appId': 'netflix',
            'chatOn': false,
            'voiceOn': false,
          }),
          201,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(InviteSheet))).pop();
      await tester.pumpAndSettle();
      expect(find.textContaining('Room settings are saved'), findsOneWidget);
      await tester.tap(find.text('SonyLIV'));
      await tester.pump();
      expect(find.text('Netflix link (optional)'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Live chat'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Live chat'));
      await tester.tap(find.text('Voice call'));
      await tester.pump();
      Future<void> edit(String key, String text) async {
        final field = find.byKey(ValueKey('$key-netflix'));
        await tester.ensureVisible(field);
        await tester.enterText(field, text);
        await tester.pump();
      }

      await edit('title', ' Dark ');
      await edit('episode', ' S2 E3 ');
      await edit('link', 'https://www.netflix.com/watch/80100172?trackId=7');
      await edit('position', '1:02:03');
      await tester.runAsync(() async {
        tester
            .widget<PrimaryPill>(
              find.byWidgetPredicate(
                (w) => w is PrimaryPill && w.label == 'Launch watch room',
              ),
            )
            .onPressed!();
        await Future<void>.delayed(Duration.zero);
      });
      expect(bodies, hasLength(1));
      expect(observer.room?.app, StreamingApp.netflix);
      expect(observer.room?.chatOn, isFalse);
      expect(observer.room?.voiceOn, isFalse);
      expect(observer.room?.initialTitle, 'Dark · S2 E3');
      expect(observer.room?.initialPosition, 3723);
      expect(observer.room?.initialVideoId, 'nf:80100172');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Invite keeps Netflix drafts private even before validation', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((req) async {
        requests.add(req);
        return req.method == 'POST'
            ? http.Response(jsonEncode({..._party, 'appId': 'netflix'}), 201)
            : http.Response('not found', 404);
      }),
    );
    await mount(tester, CreatePartyScreen(api: api));
    await tester.tap(find.text('Netflix'));
    await tester.pump();
    for (final entry in {
      'title': 'Hidden title',
      'episode': 'Episode 8',
      'link': 'https://www.netflix.com/watch/80100172?private=tracking',
      'position': '48:00:01',
    }.entries) {
      final field = find.byKey(ValueKey('${entry.key}-netflix'));
      await tester.ensureVisible(field);
      await tester.enterText(field, entry.value);
      await tester.pump();
    }
    await tester.tap(find.text('Launch watch room'));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.textContaining('48:00:00').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(find.byType(InviteSheet), findsOneWidget);
    expect(jsonDecode(requests.first.body), {
      'title': 'Watch party',
      'appId': 'netflix',
      'chatOn': true,
      'voiceOn': true,
    });
    for (final request in requests) {
      expect(
        '${request.url} ${request.body}',
        isNot(matches(r'Hidden|Episode|80100172|tracking|48:00')),
      );
    }
  });

  testWidgets('launch creates a room with the default service and modes', (
    tester,
  ) async {
    final bodies = <Map<String, dynamic>>[];
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(
          jsonEncode({
            ..._party,
            'appId': 'youtube',
            'chatOn': true,
            'voiceOn': true,
          }),
          201,
        );
      }),
    );
    final observer = await mount(tester, CreatePartyScreen(api: api));
    await tester.runAsync(() async {
      tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed!();
      await Future<void>.delayed(Duration.zero);
    });
    expect(bodies.single, {
      'title': 'Watch party',
      'appId': 'youtube',
      'chatOn': true,
      'voiceOn': true,
    });
    expect(observer.room?.app, StreamingApp.youtube);
    expect(observer.room?.chatOn, isTrue);
    expect(observer.room?.voiceOn, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('old server cannot silently ignore disabled modes', (
    tester,
  ) async {
    await mount(
      tester,
      CreatePartyScreen(api: fakeApi({'POST /api/parties': _party})),
    );
    await tester.scrollUntilVisible(
      find.text('Live chat'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Live chat'));
    await tester.pump();
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(find.byType(InviteSheet), findsNothing);
    expect(find.textContaining('server did not save'), findsOneWidget);
    expect(
      find.textContaining('server did not save').hitTestable(),
      findsOneWidget,
    );
    expect(find.textContaining('Start a new room'), findsOneWidget);
    expect(find.textContaining('ABCDEFGH'), findsNothing);
    expect(find.textContaining('Share the invite'), findsNothing);
    expect(find.textContaining('Room settings are saved'), findsNothing);
  });
}
