import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/l10n/app_text.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/companion.dart' show isLiveMatch;
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/theme/syncroom.dart';

/// The phone size the Figma frames use.
const phone = Size(390, 844);

/// An API client whose server answers from [routes] ("GET /api/voice").
ApiClient fakeApi([Map<String, Object?> routes = const {}]) => ApiClient(
  token: () async => 'token',
  base: Uri.parse('http://test'),
  httpClient: MockClient((req) async {
    final key = '${req.method} ${req.url.path}';
    if (!routes.containsKey(key)) return http.Response('not found', 404);
    final body = routes[key];
    return http.Response(jsonEncode(body), key.startsWith('POST') ? 201 : 200);
  }),
);

Future<AppPrefs> testPrefs([Map<String, Object> values = const {}]) async {
  SharedPreferences.setMockInitialValues(values);
  return AppPrefs.load();
}

/// Recent rooms owned by a signed-in account, in the supplied display order.
Future<AppPrefs> testRecentRooms(Map<String, String> rooms) async {
  final prefs = await testPrefs();
  await prefs.bindAccount('account-a');
  for (final room in rooms.entries.toList().reversed) {
    await prefs.rememberRoom(room.key, room.value);
  }
  return prefs;
}

/// Wraps [child] like the app does: SyncRoom dark theme and prefs.
Widget app(AppPrefs prefs, Widget child) => PrefsScope(
  prefs: prefs,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: AppText.localizationsDelegates,
    supportedLocales: AppText.supportedLocales,
    theme: SyncRoom.dark(),
    home: child,
  ),
);

class _IdleClient extends PartyClient {
  _IdleClient() : super(uri: () async => Uri.parse('ws://test'));

  @override
  void start() {}
}

/// A room session that never connects; tests set what it shows.
class FakeSession extends PartySession {
  FakeSession() : super('K7Q2MXAB', _IdleClient());

  @override
  bool get ready =>
      status == ConnectionStatus.connected &&
      me != null &&
      !roomFull &&
      closure == null;

  /// What a live match shows.
  MatchUpdate? fakeMatch;
  @override
  bool get isMatch => fakeMatch != null && isLiveMatch(state.mediaId);
  @override
  Map<String, double> get matchDelays => isMatch ? fakeMatch!.delays : const {};
  @override
  LineUp? get lineUp => isMatch ? fakeMatch!.line : null;

  List<String> waitingFor = const [];
  @override
  List<String> get heldFor => waitingFor;

  void show({
    required List<Member> members,
    required Member me,
    required String host,
    List<ChatMessage> chat = const [],
    List<VoicePeer> voice = const [],
    PlaybackState? state,
    ConnectionStatus status = ConnectionStatus.connected,
  }) {
    this.members = members;
    this.me = me;
    hostId = host;
    roomChat.clear();
    for (final message in chat) {
      roomChat.add(message);
    }
    voicePeers = voice;
    this.status = status;
    if (state != null) this.state = state;
    notifyListeners();
  }
}
