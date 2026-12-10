import 'dart:convert';

import 'package:http/http.dart' as http;

import '../friends/friend_models.dart';

/// Server base URL. Override with --dart-define=API_BASE=https://...
/// Default points the Android emulator at `wrangler dev` on the host.
const apiBase = String.fromEnvironment(
  'API_BASE',
  defaultValue: 'http://10.0.2.2:8787',
);

/// Supplies a current Firebase ID token (null when signed out).
typedef TokenProvider = Future<String?> Function();

class ApiException implements Exception {
  ApiException(this.status, this.body);
  final int status;
  final String body;
  @override
  String toString() => 'ApiException($status): $body';
}

class PartyInfo {
  PartyInfo({required this.id, required this.title, required this.hostUserId});
  final String id;
  final String title;
  final String hostUserId;
  factory PartyInfo.fromJson(Map<String, dynamic> j) => PartyInfo(
    id: j['id'] as String,
    title: j['title'] as String,
    hostUserId: j['hostUserId'] as String,
  );
}

/// Talks to the Worker. Every call carries a fresh Firebase ID token.
class ApiClient {
  ApiClient({required this.token, http.Client? httpClient, Uri? base})
    : _http = httpClient ?? http.Client(),
      base = base ?? Uri.parse(apiBase);

  final Uri base;
  final TokenProvider token;
  final http.Client _http;

  /// Tell the server our display name (guests) and make sure our user row exists.
  Future<void> setName(String name) async {
    final res = await _send('PUT', '/api/me', {'name': name});
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
  }

  Future<PartyInfo> createParty({String? title}) async {
    final res = await _send('POST', '/api/parties', {'title': ?title});
    if (res.statusCode != 201) throw ApiException(res.statusCode, res.body);
    return PartyInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<PartyInfo?> getParty(String code) async {
    final res = await _send('GET', '/api/parties/${code.toUpperCase()}');
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return PartyInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Friends with live presence, pending requests and your friend code.
  Future<FriendsData> friends() async {
    final res = await _send('GET', '/api/friends');
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return FriendsData.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Sends a friend request by code (accepts at once if they asked first).
  Future<AddFriendResult> addFriend(String code) async {
    final res = await _send('POST', '/api/friends', {'code': code});
    if (res.statusCode != 200 && res.statusCode != 201) {
      throw ApiException(res.statusCode, res.body);
    }
    return AddFriendResult.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  Future<void> acceptFriend(String userId) async {
    final res = await _send(
      'POST',
      '/api/friends/${Uri.encodeComponent(userId)}/accept',
    );
    if (res.statusCode ~/ 100 != 2) {
      throw ApiException(res.statusCode, res.body);
    }
  }

  /// Declines, cancels or unfriends, whichever applies.
  Future<void> removeFriend(String userId) async {
    final res = await _send(
      'DELETE',
      '/api/friends/${Uri.encodeComponent(userId)}',
    );
    if (res.statusCode ~/ 100 != 2) {
      throw ApiException(res.statusCode, res.body);
    }
  }

  /// Whether the server has voice set up (Cloudflare Realtime credentials).
  Future<bool> voiceEnabled() async {
    final res = await _send('GET', '/api/voice');
    if (res.statusCode != 200) return false;
    return (jsonDecode(res.body) as Map<String, dynamic>)['enabled'] == true;
  }

  /// Opens a Realtime session for this member in a party's voice.
  Future<String> createVoiceSession(String code) async {
    final res = await _send(
      'POST',
      '/api/parties/${code.toUpperCase()}/voice/sessions',
    );
    if (res.statusCode != 201) throw ApiException(res.statusCode, res.body);
    return (jsonDecode(res.body) as Map<String, dynamic>)['sessionId']
        as String;
  }

  /// Push or pull tracks; returns the Realtime API's answer as JSON.
  Future<Map<String, dynamic>> voiceTracks(
    String code,
    String session,
    Map<String, Object?> body,
  ) => _voiceCall('POST', code, session, 'tracks', body);

  /// Sends our SDP answer after a pull that needed renegotiation.
  Future<Map<String, dynamic>> voiceRenegotiate(
    String code,
    String session,
    Map<String, Object?> body,
  ) => _voiceCall('PUT', code, session, 'renegotiate', body);

  Future<Map<String, dynamic>> _voiceCall(
    String method,
    String code,
    String session,
    String action,
    Map<String, Object?> body,
  ) async {
    final path =
        '/api/parties/${code.toUpperCase()}/voice/sessions/$session/$action';
    final res = await _send(method, path, body);
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// WebSocket URL for a party, built fresh on every (re)connect. Mobile
  /// sockets can't always set headers, so instead of the ID token the URL
  /// carries a one-time ticket that the server issues for 60 seconds.
  Future<Uri> partySocketUri(String code) async {
    final party = code.toUpperCase();
    final res = await _send('POST', '/api/parties/$party/ticket');
    if (res.statusCode != 201) throw ApiException(res.statusCode, res.body);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '/parties/party-room/$party',
      queryParameters: {'ticket': body['ticket'] as String},
    );
  }

  Future<http.Response> _send(
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    final t = await token();
    final req = http.Request(method, base.resolve(path))
      ..headers['content-type'] = 'application/json'
      ..headers.addAll({if (t != null) 'authorization': 'Bearer $t'});
    if (body != null) req.body = jsonEncode(body);
    return http.Response.fromStream(await _http.send(req));
  }
}
