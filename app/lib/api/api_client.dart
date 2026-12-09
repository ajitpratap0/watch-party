import 'dart:convert';

import 'package:http/http.dart' as http;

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

  /// One voice signalling call, proxied by the party server to the SFU.
  /// [op] is ice, session, tracks, renegotiate or close.
  Future<Map<String, dynamic>> voice(
    String code,
    String op, [
    Map<String, Object?> body = const {},
  ]) async {
    final res = await _send(
      'POST',
      '/api/parties/${code.toUpperCase()}/voice/$op',
      body,
    );
    if (res.statusCode >= 300) throw ApiException(res.statusCode, res.body);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// WebSocket URL for a party, built fresh on every (re)connect so the
  /// token is never stale. Mobile sockets can't always set headers, so the
  /// token rides in the query string over TLS.
  Future<Uri> partySocketUri(String code) async => base.replace(
    scheme: base.scheme == 'https' ? 'wss' : 'ws',
    path: '/parties/party-room/${code.toUpperCase()}',
    queryParameters: {'token': await token() ?? ''},
  );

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
