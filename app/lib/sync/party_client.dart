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
    this.pingInterval = const Duration(seconds: 5),
  }) : _connect = connect ?? WebSocketChannel.connect,
       _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final UriBuilder uri;
  final ChannelFactory _connect;
  final int Function() _now;
  // Three missed pongs still leave time to reconnect within the server's
  // default 20-second host grace period.
  final Duration pingInterval;
  static const _setupTimeout = Duration(seconds: 10);

  /// The same for every connection of this client, so the server can drop a
  /// socket that a lost network left behind. Random and never saved.
  final String _id = _randomId();

  static String _randomId() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  final clock = ClockSync();
  int? _clockResetAt;
  int? _probeIdAtClockReset;
  final _messages = StreamController<ServerMessage>.broadcast();
  final _status = StreamController<ConnectionStatus>.broadcast();

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Timer? _pingTimer;
  Timer? _pongTimer;
  int? _lastPongAt;
  // The Worker echoes c as a JavaScript number. Reserve integers above
  // DateTime's full millisecond range, still below Number.MAX_SAFE_INTEGER.
  static const _maxClockMs = 8640000000000000;
  int _probeId = _maxClockMs;
  ({Timer timer, int sentMs})? _probe;
  Timer? _welcomeTimer;
  Timer? _retryTimer;
  final _burstTimers = <Timer>[];
  void Function()? _cancelSetup;
  int _attempt = 0;
  int _generation = 0;
  bool _started = false;
  bool _closed = false;
  Future<void>? _closing;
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

  /// Set once the server closed the room to us; the client stops for good.
  RoomClosure? get closure => _closure;
  RoomClosure? _closure;
  Stream<ConnectionStatus> get status => _status.stream;
  ConnectionStatus get currentStatus => _current;

  /// Server time now, corrected for this device's clock offset.
  int serverNow() => clock.serverNow(_now());

  /// The server answered a recent ping. A socket can look connected for
  /// seconds after its network has gone.
  bool get responsive {
    final last = _lastPongAt;
    return _current == ConnectionStatus.connected &&
        last != null &&
        _probe == null &&
        _now() - last < pingInterval.inMilliseconds + 2000;
  }

  /// A resume or network change is only a hint. Give a slow but healthy
  /// socket three seconds to reply without disturbing the normal ping cycle.
  void probeConnection() {
    if (_current != ConnectionStatus.connected || _probe != null) return;
    final generation = _generation;
    _probe = (
      timer: Timer(const Duration(seconds: 3), () => _onDisconnect(generation)),
      sentMs: _now(),
    );
    send(Outgoing.ping(++_probeId));
  }

  /// Recalibrate after foregrounding. An in-flight ping from before the
  /// switch may include the entire time spent away from the app.
  void refreshClock() {
    if (currentStatus != ConnectionStatus.connected) return;
    clock.reset();
    final now = _now();
    _clockResetAt = now;
    _probeIdAtClockReset = _probeId;
    send(Outgoing.ping(now));
  }

  void start() {
    if (_started || _closed) return;
    _started = true;
    unawaited(_open());
  }

  void send(Map<String, Object?> msg) {
    if (_current != ConnectionStatus.connected) return;
    try {
      _channel?.sink.add(jsonEncode(msg));
    } catch (_) {
      _onDisconnect(_generation);
    }
  }

  /// Close code that tells the server we left on purpose, so the host role
  /// passes on at once instead of waiting out the reconnect grace period.
  static const leaveCloseCode = 4000;

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _generation++;
    _stopTimers();
    clock.reset();
    final channel = _channel;
    final sub = _sub;
    _channel = null;
    _sub = null;
    _setStatus(ConnectionStatus.closed);
    await _release(channel, sub, leaving: true);
    await _messages.close();
    await _status.close();
  }

  bool _isCurrent(int generation) => !_closed && generation == _generation;

  void _stopTimers() {
    final cancelSetup = _cancelSetup;
    _cancelSetup = null;
    cancelSetup?.call();
    _pingTimer?.cancel();
    _pongTimer?.cancel();
    _probe?.timer.cancel();
    _probe = null;
    _welcomeTimer?.cancel();
    _retryTimer?.cancel();
    _retryTimer = null;
    for (final timer in _burstTimers) {
      timer.cancel();
    }
    _burstTimers.clear();
  }

  Future<T> _setup<T>(Future<T> operation) {
    // End a pending setup on timeout or disposal, even if its underlying
    // ticket lookup or handshake never completes.
    final abort = Completer<T>();
    void cancel() {
      if (!abort.isCompleted) {
        abort.completeError(StateError('connection attempt ended'));
      }
    }

    _cancelSetup = cancel;
    final timer = Timer(_setupTimeout, cancel);
    return Future.any([operation, abort.future]).whenComplete(() {
      timer.cancel();
      if (identical(_cancelSetup, cancel)) _cancelSetup = null;
    });
  }

  Future<void> _release(
    WebSocketChannel? channel,
    StreamSubscription<dynamic>? sub, {
    bool leaving = false,
  }) async {
    // Send the intentional leave before cancelling the listener. Neither a
    // dead socket nor a failed handshake may hold local cleanup indefinitely.
    try {
      await channel?.sink
          .close(leaving ? leaveCloseCode : null, leaving ? 'leaving' : null)
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
    try {
      await sub?.cancel().timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  void _setStatus(ConnectionStatus s) {
    _current = s;
    if (!_status.isClosed) _status.add(s);
  }

  Future<void> _open() async {
    if (_closed || _roomFull || _closure != null) return;
    _retryTimer = null;
    final generation = ++_generation;
    _setStatus(
      _attempt == 0
          ? ConnectionStatus.connecting
          : ConnectionStatus.reconnecting,
    );
    try {
      final url = await _setup(uri());
      if (!_isCurrent(generation)) return;
      clock.reset();
      _lastPongAt = null;
      _clockResetAt = null;
      _probeIdAtClockReset = null;
      final channel = _connect(
        url.replace(queryParameters: {...url.queryParameters, 'client': _id}),
      );
      _channel = channel;
      // Failed handshakes can also fail the stream before ready completes.
      // Listen now so both error paths belong to the same connection attempt.
      _sub = channel.stream.listen(
        (data) {
          if (_isCurrent(generation)) _onData(data, generation);
        },
        onDone: () => _onDisconnect(generation),
        onError: (Object _) => _onDisconnect(generation),
        cancelOnError: true,
      );
      // Keep welcome handlers from responding while send() still considers
      // the connection unavailable. A paused listener still owns stream errors.
      _sub!.pause();
      await _setup(channel.ready);
    } catch (e) {
      if (_isCurrent(generation) && e is RoomClosedException) {
        _closure = e.reason;
      }
      _onDisconnect(generation);
      return;
    }
    if (!_isCurrent(generation)) return;
    _setStatus(ConnectionStatus.connected);
    // A responsive socket alone is insufficient to resume the room.
    _welcomeTimer = Timer(_setupTimeout, () => _onDisconnect(generation));
    _sub?.resume();
    // A quick burst of pings gives a good clock estimate within a second.
    for (var i = 0; i < 5; i++) {
      _burstTimers.add(
        Timer(Duration(milliseconds: 150 * i), () {
          if (_isCurrent(generation)) send(Outgoing.ping(_now()));
        }),
      );
    }
    _pingTimer = Timer.periodic(pingInterval, (_) {
      if (_isCurrent(generation)) send(Outgoing.ping(_now()));
    });
    _awaitPong(generation);
  }

  void _awaitPong(int generation) {
    _pongTimer?.cancel();
    _pongTimer = Timer(pingInterval * 3, () => _onDisconnect(generation));
  }

  /// Test hook: drop the socket as a flaky network would. The client
  /// reconnects as usual.
  Future<void> debugDropConnection() async => _channel?.sink.close();

  void _onData(dynamic data, int generation) {
    if (data is! String) return;
    ServerMessage? msg;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map<String, dynamic>) return;
      msg = ServerMessage.fromJson(decoded);
      // Do not accept a fractional echo truncated to a matching probe ID.
      if (msg is Pong && decoded['c'] is! int) return;
    } catch (_) {
      // A valid JSON document can still violate the wire protocol's types.
      return;
    }
    if (msg == null) return;
    if (msg is Welcome) {
      _welcomeTimer?.cancel();
      _attempt = 0;
    }
    if (msg is ServerError) {
      if (msg.code == ErrorCodes.roomFull) _roomFull = true;
      _closure ??= RoomClosure.of(code: msg.code);
    }
    if (msg is Pong) {
      if (msg.clientSent > _maxClockMs) {
        final probe = _probe;
        if (probe == null || msg.clientSent != _probeId) return;
        probe.timer.cancel();
        _probe = null;
        msg = Pong(clientSent: probe.sentMs, serverTime: msg.serverTime);
        // A pre-reset probe still proves liveness, even if it was sent
        // in the same millisecond as the refresh. Never sample it.
        if (_probeId == _probeIdAtClockReset) return;
      }
      final resetAt = _clockResetAt;
      if (resetAt != null && msg.clientSent < resetAt) return;
      _awaitPong(generation);
      _lastPongAt = _now();
      clock.addSample(
        sentMs: msg.clientSent,
        serverMs: msg.serverTime,
        receivedMs: _now(),
      );
    }
    if (!_messages.isClosed) _messages.add(msg);
    if (_roomFull || _closure != null) _onDisconnect(generation);
  }

  void _onDisconnect(int generation) {
    if (!_isCurrent(generation)) return;
    final closeCode = _channel?.closeCode;
    if (closeCode == roomFullCloseCode) _roomFull = true;
    if (closeCode != null) _closure ??= RoomClosure.of(closeCode: closeCode);
    _generation++;
    _stopTimers();
    clock.reset();
    final channel = _channel;
    final sub = _sub;
    _channel = null;
    _sub = null;
    unawaited(_release(channel, sub));
    if (_roomFull || _closure != null) {
      // Retrying can't help until someone leaves; let the user decide.
      _setStatus(ConnectionStatus.closed);
      return;
    }
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closed || _retryTimer != null) return;
    _setStatus(ConnectionStatus.reconnecting);
    _attempt++;
    // 0.5s, 1s, 2s, 4s, capped at 8s, with jitter so a room doesn't stampede back.
    final base = 500 * (1 << min(4, _attempt - 1));
    final jitter = Random().nextInt(base ~/ 2 + 1);
    _retryTimer = Timer(
      Duration(milliseconds: base ~/ 2 + jitter),
      () => unawaited(_open()),
    );
  }
}
