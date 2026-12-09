import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

/// Server base URL. Override with --dart-define=API_BASE=https://...
/// Default points the Android emulator at `wrangler dev` on the host.
const apiBase = String.fromEnvironment(
  'API_BASE',
  defaultValue: 'http://10.0.2.2:8787',
);

class ApiException implements Exception {
  ApiException(this.status, this.body);
  final int status;
  final String body;
  @override
  String toString() => 'ApiException($status): $body';
}

/// Where the session token lives. Secure storage on devices; memory in tests.
abstract class TokenStore {
  Future<String?> read();
  Future<void> write(String token);
  Future<void> delete();
}

class SecureTokenStore implements TokenStore {
  const SecureTokenStore([this._storage = const FlutterSecureStorage()]);
  final FlutterSecureStorage _storage;
  static const _key = 'session_token';
  @override
  Future<String?> read() => _storage.read(key: _key);
  @override
  Future<void> write(String token) => _storage.write(key: _key, value: token);
  @override
  Future<void> delete() => _storage.delete(key: _key);
}

class MemoryTokenStore implements TokenStore {
  String? _t;
  @override
  Future<String?> read() async => _t;
  @override
  Future<void> write(String token) async => _t = token;
  @override
  Future<void> delete() async => _t = null;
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

/// Talks to the Worker: Better Auth (bearer tokens) and party records.
class ApiClient {
  ApiClient({http.Client? httpClient, TokenStore? tokens, Uri? base})
    : _http = httpClient ?? http.Client(),
      _tokens = tokens ?? const SecureTokenStore(),
      base = base ?? Uri.parse(apiBase);

  final Uri base;
  final http.Client _http;
  final TokenStore _tokens;

  String? _token;
  String? get token => _token;

  Future<bool> restoreSession() async {
    _token = await _tokens.read();
    if (_token == null) return false;
    final res = await _get('/api/auth/get-session');
    if (res.statusCode == 200 && res.body != 'null') return true;
    await signOut();
    return false;
  }

  /// Guest sign-in: just a display name. Google / Apple come next (see README).
  Future<void> signInAsGuest(String name) async {
    final res = await _post('/api/auth/sign-in/anonymous', {});
    final token = res.headers['set-auth-token'];
    if (res.statusCode != 200 || token == null) {
      throw ApiException(res.statusCode, res.body);
    }
    await _setToken(token);
    final upd = await _post('/api/auth/update-user', {'name': name});
    if (upd.statusCode != 200) throw ApiException(upd.statusCode, upd.body);
  }

  /// Native Google / Apple sign-in: exchange the provider ID token for a session.
  Future<void> signInWithIdToken({
    required String provider,
    required String idToken,
  }) async {
    final res = await _post('/api/auth/sign-in/social', {
      'provider': provider,
      'idToken': {'token': idToken},
    });
    final token = res.headers['set-auth-token'];
    if (res.statusCode != 200 || token == null) {
      throw ApiException(res.statusCode, res.body);
    }
    await _setToken(token);
  }

  Future<void> signOut() async {
    if (_token != null) {
      await _post(
        '/api/auth/sign-out',
        {},
      ).catchError((_) => http.Response('', 0));
    }
    _token = null;
    await _tokens.delete();
  }

  Future<PartyInfo> createParty({String? title}) async {
    final res = await _post('/api/parties', {'title': ?title});
    if (res.statusCode != 201) throw ApiException(res.statusCode, res.body);
    return PartyInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<PartyInfo?> getParty(String code) async {
    final res = await _get('/api/parties/${code.toUpperCase()}');
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return PartyInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// WebSocket URL for a party. Mobile sockets can't always set headers, so
  /// the session token rides in the query string over TLS.
  Uri partySocketUri(String code) => base.replace(
    scheme: base.scheme == 'https' ? 'wss' : 'ws',
    path: '/parties/party-room/${code.toUpperCase()}',
    queryParameters: {'token': _token ?? ''},
  );

  Future<void> _setToken(String t) async {
    _token = t;
    await _tokens.write(t);
  }

  Map<String, String> get _headers => {
    'content-type': 'application/json',
    if (_token != null) 'authorization': 'Bearer $_token',
  };

  Future<http.Response> _get(String path) =>
      _http.get(base.resolve(path), headers: _headers);
  Future<http.Response> _post(String path, Map<String, Object?> body) =>
      _http.post(base.resolve(path), headers: _headers, body: jsonEncode(body));
}
