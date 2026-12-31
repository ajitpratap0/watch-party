import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/create_party_screen.dart' show InviteSheet;
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/push/push_service.dart';

import 'support/harness.dart';

void main() {
  const host = 'https://watch-party.watchparty-f3678.workers.dev';

  test(
    'a malformed platform link leaves the next valid invitation usable',
    () async {
      final source = StreamController<Uri>();
      final links = InviteLinks(source.stream);
      addTearDown(links.dispose);
      source.add(Uri.parse('$host/j/%FF'));
      source.add(Uri.parse('$host/j/k7q2mxab'));
      await source.close();
      expect(links.take(), 'K7Q2MXAB');
      expect(links.take(), isNull);
    },
  );

  test('a malformed notification URL can still use its valid room ID', () {
    const invalid = '$host/j/%E2%82';
    expect(const PushPayload(url: invalid).joinCode, isNull);
    expect(
      const PushPayload(url: invalid, partyId: 'k7q2mxab').joinCode,
      'K7Q2MXAB',
    );
  });

  group('inviteCodeFrom', () {
    String? code(String url) => inviteCodeFrom(Uri.parse(url));

    test('reads the code from an invite link', () {
      expect(code('$host/j/K7Q2MXAB'), 'K7Q2MXAB');
      expect(code('$host/j/k7q2mxab'), 'K7Q2MXAB');
      expect(code('$host/j/K7Q2MXAB/'), 'K7Q2MXAB');
      expect(code('$host/j/K7Q2MXAB?utm=whatsapp#x'), 'K7Q2MXAB');
      expect(
        code('HTTPS://Watch-Party.Watchparty-F3678.workers.dev/j/K7Q2MXAB'),
        'K7Q2MXAB',
      );
    });

    test('ignores other hosts, paths and malformed codes', () {
      expect(code('https://evil.example/j/K7Q2MXAB'), isNull);
      expect(
        code(
          'https://watch-party.watchparty-f3678.workers.dev.evil.example/j/K7Q2MXAB',
        ),
        isNull,
      );
      expect(code('$host/x/K7Q2MXAB'), isNull);
      expect(code('$host/j/K7Q2MXAB/extra'), isNull);
      expect(code('$host/j/'), isNull);
      expect(code('$host/j/K7Q2MX'), isNull); // too short
      expect(code('$host/j/K7Q2MXABC'), isNull); // too long
      expect(code('$host/j/K7Q2MXA0'), isNull); // 0 isn't in the alphabet
      expect(code('$host/j/K7Q2MXAI'), isNull); // nor is I
      expect(code('$host/j/K7Q2%3CAB'), isNull);
      expect(code('$host/j/%FF'), isNull);
      expect(
        code('ftp://watch-party.watchparty-f3678.workers.dev/j/K7Q2MXAB'),
        isNull,
      );
      expect(code('$host/'), isNull);
    });

    test('rejects extra separators in the invite route', () {
      for (final path in ['//j/ABCDEFGH', '/j//ABCDEFGH', '/j/ABCDEFGH//']) {
        expect(code('$host$path'), isNull, reason: path);
      }
    });

    test('honours a custom base', () {
      final base = Uri.parse('https://links.example');
      expect(
        inviteCodeFrom(
          Uri.parse('https://links.example/j/ABCDEFGH'),
          base: base,
        ),
        'ABCDEFGH',
      );
      expect(inviteCodeFrom(Uri.parse('$host/j/ABCDEFGH'), base: base), isNull);
    });
  });

  test('inviteUri builds the share link and round-trips', () {
    final uri = inviteUri(' k7q2mxab ');
    expect(uri.toString(), '$host/j/K7Q2MXAB');
    expect(inviteCodeFrom(uri), 'K7Q2MXAB');
  });

  test('inviteMessage is generic and carries the normalized room link', () {
    expect(
      inviteMessage(' abcdefgh '),
      'Join my watch party on Yapcorn: $host/j/ABCDEFGH',
    );
    expect(inviteMessage('ABCDEFGH'), contains('my watch party'));
  });

  testWidgets('sharing a named room sends only a generic invitation', (
    tester,
  ) async {
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await tester.pumpWidget(
      app(
        await testPrefs(),
        const Scaffold(
          body: InviteSheet(
            code: 'ABCDEFGH',
            title: 'Ajit’s private movie night',
          ),
        ),
      ),
    );
    await tester.tap(find.text('Share invite'));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(calls.single.method, 'share');
    expect(calls.single.arguments, {
      'text': 'Join my watch party on Yapcorn: $host/j/ABCDEFGH',
      'subject': 'Yapcorn invitation',
    });
  });

  test('InviteLinks keeps the latest valid code until taken', () async {
    final links = StreamController<Uri>();
    final invites = InviteLinks(links.stream);
    addTearDown(invites.dispose);
    links.add(Uri.parse('https://evil.example/j/ABCDEFGH'));
    await pumpEventQueue();
    expect(invites.pending.value, isNull);
    links.add(Uri.parse('$host/j/abcdefgh'));
    await pumpEventQueue();
    expect(invites.pending.value, 'ABCDEFGH');
    expect(invites.take(), 'ABCDEFGH');
    expect(invites.pending.value, isNull);
    expect(invites.take(), isNull);
  });

  test('a malformed route does not replace a waiting invitation', () async {
    final source = StreamController<Uri>();
    final invites = InviteLinks(source.stream);
    addTearDown(invites.dispose);
    source.add(Uri.parse('$host/j/ABCDEFGH'));
    source.add(Uri.parse('$host/j//K7Q2MXAB'));
    await source.close();
    expect(invites.take(), 'ABCDEFGH');
  });

  group('InviteLinkJoiner', () {
    Future<StreamController<Uri>> mount(
      WidgetTester tester,
      Map<String, Object?> routes, {
      String? before,
    }) async {
      final links = StreamController<Uri>();
      final invites = InviteLinks(links.stream);
      addTearDown(invites.dispose);
      if (before != null) {
        links.add(Uri.parse(before));
        await tester.pump();
      }
      final api = fakeApi(routes);
      await tester.pumpWidget(
        app(
          await testPrefs(),
          InviteLinkJoiner(
            links: invites,
            api: api,
            child: const Scaffold(body: Text('home')),
          ),
        ),
      );
      return links;
    }

    const party = {
      'GET /api/parties/ABCDEFGH': {
        'id': 'ABCDEFGH',
        'title': 'Movie night',
        'hostUserId': 'u1',
      },
      'GET /api/voice': {'enabled': false},
    };

    testWidgets('a link opened before sign-in joins once mounted', (
      tester,
    ) async {
      await mount(tester, party, before: '$host/j/ABCDEFGH');
      await tester.pumpAndSettle();
      expect(find.byType(JoinPartyScreen), findsOneWidget);
    });

    testWidgets('a link opened while running joins', (tester) async {
      final links = await mount(tester, party);
      await tester.pumpAndSettle();
      expect(find.byType(JoinPartyScreen), findsNothing);
      links.add(Uri.parse('$host/j/ABCDEFGH'));
      await tester.pumpAndSettle();
      expect(find.byType(JoinPartyScreen), findsOneWidget);
    });

    for (final (mediaId, service) in [
      ('nf:80100172', 'Netflix'),
      ('jc:movie', 'JioHotstar'),
      ('pv:1234567890', 'Prime Video'),
      ('sl:movie', 'SonyLIV'),
      ('atv:movie', 'Apple TV'),
      ('z5:movie', 'Zee5'),
      ('hs:movie', 'JioHotstar'),
      ('dQw4w9WgXcQ', 'YouTube'),
    ]) {
      testWidgets('invite previews $service for $mediaId', (tester) async {
        await mount(tester, {
          ...party,
          'GET /api/parties/ABCDEFGH': {
            ...party['GET /api/parties/ABCDEFGH']!,
            'live': {
              'state': {'mediaId': mediaId},
            },
          },
        }, before: '$host/j/ABCDEFGH');
        await tester.pumpAndSettle();
        expect(find.text('Watching on $service'), findsOneWidget);
        expect(find.text('Join watch room'), findsOneWidget);
        if (service != 'YouTube') {
          expect(find.textContaining('YouTube'), findsNothing);
          expect(find.textContaining('press Play yourself'), findsWidgets);
          expect(find.textContaining('Account linked'), findsNothing);
          expect(find.text('Connect $service'), findsNothing);
        }
      });
    }

    testWidgets('an invite without playback does not promise YouTube', (
      tester,
    ) async {
      await mount(tester, party, before: '$host/j/ABCDEFGH');
      await tester.pumpAndSettle();
      expect(find.textContaining('YouTube'), findsNothing);
      expect(find.text('Join watch room'), findsOneWidget);
    });

    testWidgets('an unknown room shows a message', (tester) async {
      final links = await mount(tester, const {});
      links.add(Uri.parse('$host/j/ZZZZZZZZ'));
      await tester.pumpAndSettle();
      expect(find.byType(JoinPartyScreen), findsNothing);
      expect(find.textContaining('No room with that code'), findsOneWidget);
    });
  });

  testWidgets('InviteSheet shows the link and a share action', (tester) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        const Scaffold(
          body: InviteSheet(code: 'ABCDEFGH', title: 'Movie'),
        ),
      ),
    );
    expect(find.text('$host/j/ABCDEFGH'), findsOneWidget);
    expect(find.text('Share invite'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy room code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
