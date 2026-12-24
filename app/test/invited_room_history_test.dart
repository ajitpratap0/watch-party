import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

const _code = 'K7Q2MXAB';
const _title = 'Alice’s watch party';

http.Response _created({bool voiceOn = true}) => http.Response(
  jsonEncode({
    'id': _code,
    'title': _title,
    'hostUserId': 'alice',
    'appId': 'youtube',
    'chatOn': true,
    'voiceOn': voiceOn,
  }),
  201,
  headers: {'content-type': 'application/json'},
);

ApiClient _api(Future<http.Response> Function(http.Request) create) =>
    ApiClient(
      token: () async => 'token',
      base: Uri.parse('http://test'),
      requestTimeout: const Duration(seconds: 2),
      httpClient: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/api/parties') {
          return create(request);
        }
        if (request.url.path == '/api/parties/$_code') {
          return http.Response(
            _created().body,
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/api/voice') {
          return http.Response('{"enabled":false}', 200);
        }
        return http.Response('{}', 404);
      }),
    );

Widget _home(AppPrefs prefs, ApiClient api) => app(
  prefs,
  Scaffold(
    body: HomeScreen(
      api: api,
      userName: 'Alice',
      isGuest: false,
      onManageApps: () {},
    ),
  ),
);

/// Hold completion after the visible history update, like delayed persistence.
class _HeldHistoryPrefs extends AppPrefs {
  _HeldHistoryPrefs(super.store);
  final saved = Completer<void>();
  final release = Completer<void>();
  int writes = 0;

  @override
  Future<void> rememberRoom(String code, String title) async {
    await super.rememberRoom(code, title);
    writes++;
    if (!saved.isCompleted) saved.complete();
    await release.future;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  void phoneSize(WidgetTester tester) {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  testWidgets('an invited room survives Back and restart and rejoins once', (
    tester,
  ) async {
    phoneSize(tester);
    var creates = 0;
    final api = _api((_) async {
      creates++;
      return _created();
    });
    final prefs = await AppPrefs.load();
    await prefs.bindAccount('alice');
    await tester.pumpWidget(_home(prefs, api));
    await tester.tap(find.text('Start party'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(find.byType(InviteSheet), findsOneWidget);
    expect(prefs.recentRooms.map((r) => (r.code, r.title)), [(_code, _title)]);

    Navigator.of(tester.element(find.byType(InviteSheet))).pop();
    await tester.pumpAndSettle();
    // Opening Invite again reuses the room rather than creating another one.
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(InviteSheet))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(creates, 1);
    expect(prefs.recentRooms, hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    final reloaded = await AppPrefs.load();
    await reloaded.bindAccount('alice');
    await tester.pumpWidget(_home(reloaded, api));
    expect(find.text(_title), findsOneWidget);
    await tester.tap(find.text(_title));
    await tester.pumpAndSettle();
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      _code,
    );
    expect(creates, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one Invite while saving presents exactly one sheet', (
    tester,
  ) async {
    phoneSize(tester);
    final prefs = _HeldHistoryPrefs(await SharedPreferences.getInstance());
    await prefs.bindAccount('alice');
    await tester.pumpWidget(
      app(prefs, CreatePartyScreen(api: _api((_) async => _created()))),
    );
    await tester.tap(find.text('Invite'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(prefs.saved.isCompleted, isTrue);
    await tester.tap(find.text('Invite'));
    await tester.pump();
    prefs.release.complete();
    await tester.pumpAndSettle();
    expect(prefs.writes, 1);
    expect(find.byType(InviteSheet), findsOneWidget);
    Navigator.of(tester.element(find.byType(InviteSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(InviteSheet), findsNothing);
  });

  for (final failure in ['server error', 'timeout', 'unsupported settings']) {
    testWidgets('$failure cannot save an unconfirmed or incompatible room', (
      tester,
    ) async {
      phoneSize(tester);
      final pending = Completer<http.Response>();
      final api = _api(
        (_) async => switch (failure) {
          'server error' => http.Response('{}', 503),
          'timeout' => pending.future,
          _ => _created(voiceOn: false),
        },
      );
      final prefs = await AppPrefs.load();
      await prefs.bindAccount('alice');
      await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
      await tester.tap(find.text('Invite'));
      await tester.pump();
      if (failure == 'timeout') {
        await tester.pump(const Duration(seconds: 3));
      }
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsNothing);
      expect(prefs.recentRooms, isEmpty);
      if (failure == 'timeout') {
        pending.complete(_created());
        await tester.pumpAndSettle();
        expect(prefs.recentRooms, isEmpty);
        expect(find.byType(InviteSheet), findsNothing);
      }
      final reloaded = await AppPrefs.load();
      await reloaded.bindAccount('alice');
      expect(reloaded.recentRooms, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'an account change before confirmation cannot save the old room',
    (tester) async {
      phoneSize(tester);
      final response = Completer<http.Response>();
      final api = _api((_) => response.future);
      final prefs = await AppPrefs.load();
      await prefs.bindAccount('alice');
      await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
      await tester.tap(find.text('Invite'));
      await tester.pump();
      await prefs.bindAccount('bob');
      response.complete(_created());
      await tester.pumpAndSettle();
      expect(prefs.recentRooms, isEmpty);
      expect(find.byType(InviteSheet), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an account change during history persistence cannot open Invite',
    (tester) async {
      phoneSize(tester);
      final prefs = _HeldHistoryPrefs(await SharedPreferences.getInstance());
      await prefs.bindAccount('alice');
      await tester.pumpWidget(
        app(prefs, CreatePartyScreen(api: _api((_) async => _created()))),
      );
      await tester.tap(find.text('Invite'));
      // Saving keeps the submit progress indicator active.
      await tester.pump(const Duration(milliseconds: 100));
      expect(prefs.saved.isCompleted, isTrue);
      expect(find.byType(InviteSheet), findsNothing);
      await prefs.bindAccount('bob');
      prefs.release.complete();
      await tester.pumpAndSettle();
      expect(prefs.recentRooms, isEmpty);
      expect(find.byType(InviteSheet), findsNothing);
      final reloaded = await AppPrefs.load();
      await reloaded.bindAccount('bob');
      expect(reloaded.recentRooms, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
