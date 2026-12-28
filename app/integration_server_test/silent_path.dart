import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Stop delivering inbound frames without closing the first real socket.
/// Replacement connections use the unmodified transport.
class SilentPath {
  _FirstChannel? _first;
  final droppedPong = Completer<void>();

  WebSocketChannel connect(Uri uri) {
    final channel = WebSocketChannel.connect(uri);
    if (_first != null) return channel;
    return _first = _FirstChannel(channel, droppedPong);
  }

  void silence() => _first!.silent = true;
}

class _FirstChannel implements WebSocketChannel {
  _FirstChannel(this.inner, this.droppedPong);
  final WebSocketChannel inner;
  final Completer<void> droppedPong;
  bool silent = false;

  @override
  late final Stream<dynamic> stream = inner.stream.where((data) {
    if (!silent) return true;
    if (!droppedPong.isCompleted && data is String) {
      final frame = jsonDecode(data) as Map<String, dynamic>;
      // Verify that the first probe ID survives the Worker round trip
      // exactly. An ordinary clock ping must not satisfy this fixture.
      if (frame['t'] == 'pong' && frame['c'] == 8640000000000001) {
        droppedPong.complete();
      }
    }
    return false;
  });

  @override
  WebSocketSink get sink => inner.sink;
  @override
  Future<void> get ready => inner.ready;
  @override
  int? get closeCode => inner.closeCode;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
