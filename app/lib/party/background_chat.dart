import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../sync/protocol.dart';
import 'party_session.dart';

/// Carries room chat to Android while the viewer watches in another app: a
/// notification with a quick reply, or a chat bubble. Needs a live room socket,
/// which only voice's foreground service guarantees in the background.
class BackgroundChat with WidgetsBindingObserver {
  BackgroundChat(this.session) {
    if (!_supported) return;
    _owner = this;
    channel.setMethodCallHandler(_onCall);
    _invoke('open');
    session.roomChat.addListener(_onChat);
    WidgetsBinding.instance.addObserver(this);
  }

  final PartySession session;

  static const channel = MethodChannel('app.watchparty/room_chat');

  /// A reply counts as sent once the room echoes it.
  static const echoTimeout = Duration(seconds: 6);

  // Android shows one conversation, for the latest room opened.
  static BackgroundChat? _owner;

  final bool _supported =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final _waiting = <(String, Completer<bool>)>[];
  String? _lastId;
  bool _disposed = false;

  bool get _owned => !_disposed && identical(_owner, this);
  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _onChat() {
    if (!_owned) return;
    final messages = session.chat;
    if (messages.isEmpty) {
      // The room turned chat off.
      _lastId = null;
      _invoke('open');
      return;
    }
    final fresh = messages.reversed
        .takeWhile((message) => message.id != _lastId)
        .toList()
        .reversed;
    _lastId = messages.last.id;
    for (final message in fresh) {
      _forward(message);
    }
  }

  void _forward(ChatMessage message) {
    final mine = message.from.id == session.me?.id;
    _invoke('message', {
      'id': message.id,
      'name': message.from.name,
      'text': message.text,
      'at': message.at,
      'mine': mine,
      'notify': !_foreground,
    });
    if (!mine) return;
    final index = _waiting.indexWhere((w) => w.$1 == message.text);
    if (index >= 0) _waiting.removeAt(index).$2.complete(true);
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'reply') throw MissingPluginException();
    final text = (call.arguments as String).trim();
    if (!_owned ||
        !session.ready ||
        !session.chatOn ||
        text.isEmpty ||
        text.length > maxChatLength) {
      return false;
    }
    final waiting = (text, Completer<bool>());
    _waiting.add(waiting);
    session.sendChat(text);
    return waiting.$2.future.timeout(
      echoTimeout,
      onTimeout: () {
        _waiting.remove(waiting);
        return false;
      },
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in the room, the transcript shows everything.
    if (state == AppLifecycleState.resumed && _owned) _invoke('hide');
  }

  static void _invoke(String method, [Object? arguments]) {
    unawaited(
      channel.invokeMethod<Object?>(method, arguments).catchError((Object e) {
        debugPrint('chat: background update failed (${e.runtimeType})');
        return null;
      }),
    );
  }

  void dispose() {
    if (_disposed) return;
    final owned = _owned;
    _disposed = true;
    for (final (_, sent) in _waiting) {
      sent.complete(false);
    }
    _waiting.clear();
    if (!_supported) return;
    session.roomChat.removeListener(_onChat);
    WidgetsBinding.instance.removeObserver(this);
    if (!owned) return;
    _owner = null;
    _invoke('close');
  }
}
