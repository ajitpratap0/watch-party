import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../l10n.dart';
import '../build_config.dart';
import '../friends/friend_models.dart';
import '../sync/protocol.dart' show Member, RoomClosedException, RoomClosure;
import '../telemetry/telemetry.dart';

/// Server base URL. Override with --dart-define=API_BASE=https://...
/// Default points the Android emulator at `wrangler dev` on the host.
const apiBase = String.fromEnvironment(
  'API_BASE',
  defaultValue: androidBeta ? betaOrigin : 'http://10.0.2.2:8787',
);

/// Supplies a current Firebase ID token (null when signed out).
typedef TokenProvider = Future<String?> Function();

class ApiException implements Exception {
  ApiException(this.status, this.body);
  final int status;
  final String body;
  @override
  String toString() => 'ApiException($status)';
}

/// No response arrived before the request deadline. A mutation may already
/// have reached the server, so callers must not retry it automatically.
class ApiTimeoutException implements Exception {
  @override
  String toString() => appText.errorTheRequestTimedOutCheck;
}

class PartyInfo {
  PartyInfo({
    required this.id,
    required this.title,
    required this.hostUserId,
    this.mediaId,
    this.appId,
    this.chatOn = true,
    this.voiceOn = true,
  });
  final String id;
  final String title;
  final String hostUserId;
  final String? mediaId;
  final String? appId;
  final bool chatOn;
  final bool voiceOn;
  factory PartyInfo.fromJson(Map<String, dynamic> j) => PartyInfo(
    id: j['id'] as String,
    title: j['title'] as String,
    hostUserId: j['hostUserId'] as String,
    appId: switch (j['appId']) {
      final String id when id.isNotEmpty => id,
      _ => null,
    },
    chatOn: _modeFromJson(j, 'chatOn'),
    voiceOn: _modeFromJson(j, 'voiceOn'),
    mediaId: switch (j['live']) {
      {'state': {'mediaId': final String id}} when id.isNotEmpty => id,
      _ => null,
    },
  );

  static bool _modeFromJson(Map<String, dynamic> json, String key) {
    if (!json.containsKey(key)) return true;
    final value = json[key];
    if (value is bool) return value;
    throw FormatException('Invalid room mode: $key');
  }
}

/// Talks to the Worker. Every call carries a fresh Firebase ID token.
class ApiClient {
  ApiClient({
    required this.token,
    this.telemetry,
    http.Client? httpClient,
    Uri? base,
    this.requestTimeout = const Duration(seconds: 8),
  }) : assert(requestTimeout > Duration.zero),
       _http = httpClient ?? http.Client(),
       base = base ?? Uri.parse(apiBase);

  final Uri base;
  final TokenProvider token;
  final Telemetry? telemetry;

  Future<T> _observed<T>(
    RoomOperation operation,
    Future<T> Function() request,
  ) => telemetry?.observe(operation, request) ?? request();
  final http.Client _http;

  /// One budget for token lookup, response headers and the full body. The
  /// default also fits within the party socket's ten-second setup deadline.
  final Duration requestTimeout;

  /// Tell the server our display name (guests) and make sure our user row exists.
  Future<void> setName(String name) async {
    final res = await _send('PUT', '/api/me', {'name': name});
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
  }

  Future<PartyInfo> createParty({
    String? title,
    String? idempotencyKey,
    String appId = 'youtube',
    bool chatOn = true,
    bool voiceOn = true,
  }) => _observed(RoomOperation.create, () async {
    final res = await _send(
      'POST',
      '/api/parties',
      {'title': ?title, 'appId': appId, 'chatOn': chatOn, 'voiceOn': voiceOn},
      {'idempotency-key': ?idempotencyKey},
    );
    if (res.statusCode != 201) throw ApiException(res.statusCode, res.body);
    return PartyInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  });

  Future<PartyInfo?> getParty(String code) =>
      _observed(RoomOperation.lookup, () async {
        final res = await _send('GET', '/api/parties/${code.toUpperCase()}');
        if (res.statusCode == 404) return null;
        if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
        return PartyInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
      });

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

  /// Registers (or refreshes) this device's push token for the signed-in user.
  Future<void> registerDevice(String token, String platform) async {
    final res = await _send('PUT', '/api/devices', {
      'token': token,
      'platform': platform,
    });
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
  }

  /// Forgets this device's push token (sign-out). Already gone counts as done.
  Future<void> unregisterDevice(String token) async {
    final res = await _send(
      'DELETE',
      '/api/devices/${Uri.encodeComponent(token)}',
    );
    if (res.statusCode ~/ 100 != 2 && res.statusCode != 404) {
      throw ApiException(res.statusCode, res.body);
    }
  }

  /// Pushes an invite to [userIds] (accepted friends). Returns how many.
  Future<int> inviteFriends(String code, List<String> userIds) async {
    final res = await _send(
      'POST',
      '/api/parties/${code.toUpperCase()}/invite',
      {'userIds': userIds},
    );
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return ((jsonDecode(res.body) as Map<String, dynamic>)['invited'] as num?)
            ?.toInt() ??
        userIds.length;
  }

  Future<List<Member>> blockedPeople() async {
    final res = await _send('GET', '/api/blocks');
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    return [
      for (final m in body['blocked'] as List)
        Member.fromJson(m as Map<String, dynamic>),
    ];
  }

  /// [roomCode]: a shared room. If it's yours, they are turned away at once.
  Future<void> blockPerson(String userId, {String? roomCode}) => _change(
    'PUT',
    '/api/blocks/${Uri.encodeComponent(userId)}',
    {'partyId': ?roomCode},
  );

  Future<void> unblockPerson(String userId) =>
      _change('DELETE', '/api/blocks/${Uri.encodeComponent(userId)}');

  /// [message]: the reported chat text. The server deletes chat within minutes.
  Future<void> report(
    String userId, {
    required String reason,
    String? details,
    String? roomCode,
    String? message,
  }) => _change('POST', '/api/reports', {
    'userId': userId,
    'reason': reason,
    'details': ?details,
    'partyId': ?roomCode,
    'message': ?message,
  });

  Future<void> removeFromRoom(String code, String userId) => _change(
    'POST',
    '/api/parties/${code.toUpperCase()}/remove',
    {'userId': userId},
  );

  /// Ends a room this account created, for everyone and for good.
  Future<void> endRoom(String code) =>
      _change('POST', '/api/parties/${code.toUpperCase()}/end');

  /// Erases this account's server data. Repeating it after a failure is safe.
  Future<void> deleteAccount() async {
    // 202 means one more pass, for an account with hundreds of rooms.
    while (await _change('DELETE', '/api/me') == 202) {}
  }

  Future<int> _change(
    String method,
    String path, [
    Map<String, Object?>? body,
  ]) async {
    http.Response res;
    try {
      res = await _send(method, path, body);
    } on http.ClientException {
      // The server can close an idle connection just as it is reused. PUT and
      // DELETE are safe to repeat even if the first one did arrive.
      if (method == 'POST') rethrow;
      res = await _send(method, path, body);
    }
    if (res.statusCode ~/ 100 != 2) {
      throw ApiException(res.statusCode, res.body);
    }
    return res.statusCode;
  }

  /// Whether the server has voice set up (Cloudflare Realtime credentials).
  Future<bool> voiceEnabled() async {
    final res = await _send('GET', '/api/voice');
    // A server from before voice existed has no such route.
    if (res.statusCode == 404) return false;
    if (res.statusCode != 200) throw ApiException(res.statusCode, res.body);
    return (jsonDecode(res.body) as Map<String, dynamic>)['enabled'] == true;
  }

  /// One voice signalling call, proxied by the party server to the SFU.
  /// Optional timings belong to this request and contain elapsed ms only.
  /// Response timing separates sending through headers from reading the body.
  /// [op] is ice, session, publish, tracks, renegotiate or close.
  Future<Map<String, dynamic>> voice(
    String code,
    String op, [
    Map<String, Object?> body = const {},
    void Function(int elapsedMs)? onTokenMeasured,
    void Function(int headersMs, int bodyMs)? onResponseMeasured,
  ]) async {
    final res = await _send(
      'POST',
      '/api/parties/${code.toUpperCase()}/voice/$op',
      body,
      const {},
      onTokenMeasured,
      onResponseMeasured,
    );
    if (res.statusCode >= 300) throw ApiException(res.statusCode, res.body);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// WebSocket URL for a party, built fresh on every (re)connect. Mobile
  /// sockets can't always set headers, so instead of the ID token the URL
  /// carries a one-time ticket that the server issues for 60 seconds.
  Future<Uri> partySocketUri(String code) async {
    final party = code.toUpperCase();
    final res = await _send('POST', '/api/parties/$party/ticket');
    if (res.statusCode == 410) {
      throw const RoomClosedException(RoomClosure.ended);
    }
    if (res.statusCode == 404) {
      throw const RoomClosedException(RoomClosure.unavailable);
    }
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
    Map<String, String> headers = const {},
    void Function(int elapsedMs)? onTokenMeasured,
    void Function(int headersMs, int bodyMs)? onResponseMeasured,
  ]) async {
    final abort = Completer<void>();
    var expired = false;

    Future<http.Response> perform() async {
      final tokenTimer = onTokenMeasured == null
          ? null
          : (Stopwatch()..start());
      final t = await token();
      tokenTimer?.stop();
      // Future.timeout cannot cancel token lookup. Never let its late result
      // start a mutation after the caller has already received a timeout.
      if (expired) throw ApiTimeoutException();
      if (tokenTimer != null) onTokenMeasured!(tokenTimer.elapsedMilliseconds);
      final req =
          http.AbortableRequest(
              method,
              base.resolve(path),
              abortTrigger: abort.future,
            )
            ..headers['content-type'] = 'application/json'
            ..headers.addAll(headers)
            ..headers.addAll({if (t != null) 'authorization': 'Bearer $t'});
      if (body != null) req.body = jsonEncode(body);
      if (onResponseMeasured == null) {
        return http.Response.fromStream(await _http.send(req));
      }
      final timer = Stopwatch()..start();
      final streamed = await _http.send(req);
      final headersElapsed = timer.elapsed;
      final response = await http.Response.fromStream(streamed);
      timer.stop();
      // A transport may still finish after the deadline and abort trigger.
      if (!expired) {
        onResponseMeasured(
          headersElapsed.inMilliseconds,
          (timer.elapsed - headersElapsed).inMilliseconds,
        );
      }
      return response;
    }

    return perform().timeout(
      requestTimeout,
      onTimeout: () {
        expired = true;
        abort.complete();
        throw ApiTimeoutException();
      },
    );
  }
}
