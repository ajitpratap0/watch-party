import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/join_party_screen.dart';

import 'support/harness.dart';

const _preview = {
  'id': 'ABCDEFGH',
  'title': 'Movie night',
  'hostUserId': '',
  'appId': 'netflix',
  'chatOn': false,
  'voiceOn': false,
};

void main() {
  test('unchanged Dart parser accepts a minimal private preview', () async {
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/api/parties/ABCDEFGH');
        return http.Response(jsonEncode(_preview), 200);
      }),
    );
    final party = (await api.getParty('abcdefgh'))!;
    expect((party.id, party.title), ('ABCDEFGH', 'Movie night'));
    expect(party.hostUserId, isEmpty);
    expect(party.mediaId, isNull);
    expect(
      (party.appId, party.chatOn, party.voiceOn),
      ('netflix', false, false),
    );
  });

  test(
    'old Worker responses still retain live selection and default modes',
    () {
      final party = PartyInfo.fromJson({
        'id': 'ABCDEFGH',
        'title': 'Legacy night',
        'hostUserId': 'original-creator',
        'live': {
          'state': {'mediaId': 'nf:80100172'},
        },
      });
      expect(party.hostUserId, 'original-creator');
      expect(party.mediaId, 'nf:80100172');
      expect(party.appId, isNull);
      expect(party.chatOn, isTrue);
      expect(party.voiceOn, isTrue);
    },
  );

  test('creation still parses the required creator identity', () async {
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((request) async {
        expect(request.method, 'POST');
        return http.Response(
          jsonEncode({..._preview, 'hostUserId': 'original-creator'}),
          201,
        );
      }),
    );
    final party = await api.createParty();
    expect(party.hostUserId, 'original-creator');
    expect(
      () => PartyInfo.fromJson({..._preview}..remove('hostUserId')),
      throwsA(isA<TypeError>()),
    );
  });

  for (final chatOn in [false, true]) {
    for (final voiceOn in [false, true]) {
      testWidgets('minimal preview preserves chat=$chatOn voice=$voiceOn', (
        tester,
      ) async {
        final party = PartyInfo.fromJson({
          ..._preview,
          'chatOn': chatOn,
          'voiceOn': voiceOn,
        });
        await tester.pumpWidget(
          app(
            await testPrefs(),
            JoinPartyScreen(
              api: fakeApi({
                'GET /api/voice': {'enabled': true},
              }),
              party: party,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Watching on Netflix'), findsOneWidget);
        expect(
          find.text('Chat is off in this room'),
          chatOn ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('Voice is on in this room'),
          voiceOn ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Voice is off in this room'),
          voiceOn ? findsNothing : findsOneWidget,
        );
        expect(
          find.textContaining('nmute'),
          voiceOn ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
