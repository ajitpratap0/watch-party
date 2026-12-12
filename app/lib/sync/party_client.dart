import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'clock.dart';
import 'protocol.dart';

enum ConnectionStatus { connecting, connected, reconnecting, closed }

/// Builds the socket URL (with a fresh token) for each connection attempt.
typedef UriBuilder = Future<Uri> Function();

/// Opens a [WebSocketChannel]; swapped out in tests.
typedef ChannelFactory = WebSocketChannel Function(Uri uri);

/// One party socket: connects, keeps the clock in sync, reconnects with
/// backoff, and exposes decoded server messages.
class PartyClient {
  PartyClient({
    required this.uri,
    ChannelFactory? connect,
    int Function()? now,
    this.pingInterval = const Duration(seconds: 10),
  }) : _connect = connect ?? WebSocketChannel.connect,
       _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final UriBuilder uri;
  final ChannelFactory _connect;
  final int Function() _now;
  final Duration pingInterval;

  final clock = ClockSync();
  final _messages = StreamController<ServerMessage>.broadcast();
  final _status = StreamController<ConnectionStatus>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _pingTimer;
  Timer? _retryTimer;
  int _attempt = 0;
  bool _closed = false;
  ConnectionStatus _current = ConnectionStatus.closed;

  Stream<ServerMessage> get messages => _messages.stream;

  /// Reactions from anyone in the room (this member's own too).
  late final Stream<ReactionReceived> reactions = messages
      .where((m) => m is ReactionReceived)
      .cast<ReactionReceived>();

  /// True once the server turned us away because the room is full. The
  /// client then stops reconnecting and stays [ConnectionStatus.closed].
  bool get roomFull => _roomFull;
  bool _roomFull = false;
  Stream<ConnectionStatus> get status => _status.stream;
  ConnectionStatus get currentStatus => _current;

  /// Server time now, corrected for this device's clock offset.
  int serverNow() => clock.serverNow(_now());

  void start() {
    _closed = false;
    _open();
  }

  void send(Map<String, Object?> msg) {
    if (_current != ConnectionStatus.connected) return;
    _channel?.sink.add(jsonEncode(msg));
  }

  /// Close code that tells the server we left on purpose, so the host role
  /// passes on at once instead of waiting out the reconnect grace period.
  static const leaveCloseCode = 4000;

  Future<void> close() async {
    _closed = true;
    _pingTimer?.cancel();
    _retryTimer?.cancel();
    // Send the leave close code before dropping our listener: cancelling the
    // stream first can close the socket without it, and the server would
    // then treat a deliberate leave as a drop and hold the host role.
    await _channel?.sink.close(leaveCloseCode, 'leaving');
    await _sub?.cancel();
    _setStatus(ConnectionStatus.closed);
    await _messages.close();
    await _status.close();
  }

  void _setStatus(ConnectionStatus s) {
    _current = s;
    if (!_status.isClosed) _status.add(s);
  }

  Future<void> _open() async {
    _setStatus(
      _attempt == 0
          ? ConnectionStatus.connecting
          : ConnectionStatus.reconnecting,
    );
    final Uri url;
    try {
      url = await uri();
    } catch (_) {
      _scheduleRetry();
      return;
    }
    if (_closed) return;
    final channel = _connect(url);
    _channel = channel;
    try {
      await channel.ready;
    } catch (_) {
      _scheduleRetry();
      return;
    }
    if (_closed) return;
    _attempt = 0;
    clock.reset();
    _setStatus(ConnectionStatus.connected);
    _sub = channel.stream.listen(
      _onData,
      onDone: _onDisconnect,
      onError: (_) => _onDisconnect(),
      cancelOnError: true,
    );
    // A quick burst of pings gives a good clock estimate within a second.
    for (var i = 0; i < 5; i++) {
      Future.delayed(
        Duration(milliseconds: 150 * i),
        () => send(Outgoing.ping(_now())),
      );
    }
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(
      pingInterval,
      (_) => send(Outgoing.ping(_now())),
    );
  }

  /// Test hook: drop the socket as a flaky network would. The client
  /// reconnects as usual.
  Future<void> debugDropConnection() async => _channel?.sink.close();

  void _onData(dynamic data) {
    if (data is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    final msg = ServerMessage.fromJson(decoded);
    if (msg == null) return;
    if (msg is ServerError && msg.code == ErrorCodes.roomFull) _roomFull = true;
    if (msg is Pong) {
      clock.addSample(
        sentMs: msg.clientSent,
        serverMs: msg.serverTime,
        receivedMs: _now(),
      );
    }
    if (!_messages.isClosed) _messages.add(msg);
  }

  void _onDisconnect() {
    _pingTimer?.cancel();
    if (_closed) return;
    if (_channel?.closeCode == roomFullCloseCode) _roomFull = true;
    if (_roomFull) {
      // Retrying can't help until someone leaves; let the user decide.
      _setStatus(ConnectionStatus.closed);
      return;
    }
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closed) return;
    _setStatus(ConnectionStatus.reconnecting);
    _attempt++;
    // 0.5s, 1s, 2s, 4s, capped at 8s, with jitter so a room doesn't stampede back.
    final base = min(8000, 500 * pow(2, _attempt - 1).toInt());
    final jitter = Random().nextInt(base ~/ 2 + 1);
    _retryTimer = Timer(Duration(milliseconds: base ~/ 2 + jitter), _open);
  }
}
