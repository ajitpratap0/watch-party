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
  BackgroundChat(this.session, {this.onUnsent}) {
    if (!_supported) return;
    _owner = this;
    channel.setMethodCallHandler(_onCall);
    _invoke('open');
    session.roomChat.addListener(_onChat);
    session.addListener(_onSession);
    WidgetsBinding.instance.addObserver(this);
  }

  final PartySession session;

  /// Replies that failed in the notification or bubble, given to the room when
  /// the viewer returns to it.
  final void Function(List<String> texts)? onUnsent;

  static const channel = MethodChannel('app.watchparty/room_chat');

  /// A reply counts as sent once the room echoes it.
  static const echoTimeout = Duration(seconds: 6);

  /// Messages Android keeps, as in RoomChatLog.kt. The room keeps more, so a
  /// message missing from it was removed rather than aged out.
  static const nativeLimit = 30;

  // Android shows one conversation, for the latest room opened.
  static BackgroundChat? _owner;

  final bool _supported =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Replies sent but not yet echoed, by text.
  final _pending = <String, Completer<String>>{};
  final _shown = <String>[];
  bool _disposed = false;

  bool get _owned => !_disposed && identical(_owner, this);
  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _onChat() {
    if (!_owned) return;
    final messages = session.chat;
    final present = {for (final message in messages) message.id};
    final removed = _shown.any((id) => !present.contains(id));
    if (removed) {
      // Chat was turned off, or someone was blocked. Android must forget
      // those messages too, without announcing the rest again.
      _shown.clear();
      _invoke('open');
    }
    final recent = messages.length > nativeLimit
        ? messages.sublist(messages.length - nativeLimit)
        : messages;
    for (final message in recent) {
      if (_shown.contains(message.id)) continue;
      _shown.add(message.id);
      if (_shown.length > nativeLimit) _shown.removeAt(0);
      _forward(message, notify: !removed && !_foreground);
    }
  }

  void _forward(ChatMessage message, {required bool notify}) {
    final mine = message.from.id == session.me?.id;
    _invoke('message', {
      'id': message.id,
      'name': message.from.name,
      'text': message.text,
      'at': message.at,
      'mine': mine,
      'notify': notify,
    });
    if (mine) _pending.remove(message.text)?.complete('sent');
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'reply') throw MissingPluginException();
    final text = (call.arguments as String).trim();
    if (!_owned ||
        !session.ready ||
        !session.chatOn ||
        text.isEmpty ||
        text.length > maxChatLength) {
      return 'refused';
    }
    // A retry while the first copy may still arrive waits for that copy.
    var echo = _pending[text];
    if (echo == null) {
      echo = _pending[text] = Completer<String>();
      session.sendChat(text);
    }
    return echo.future.timeout(echoTimeout, onTimeout: () => 'unconfirmed');
  }

  /// A lost connection may have taken the reply with it. Let a retry send it.
  void _onSession() {
    if (session.ready || _pending.isEmpty) return;
    _settle('unconfirmed');
  }

  void _settle(String result) {
    for (final echo in _pending.values) {
      echo.complete(result);
    }
    _pending.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in the room, the transcript shows everything.
    if (state == AppLifecycleState.resumed && _owned) unawaited(_takeOver());
  }

  Future<void> _takeOver() async {
    final unsent = await _call('hide');
    if (!_owned || unsent is! List || unsent.isEmpty) return;
    onUnsent?.call(unsent.whereType<String>().toList());
  }

  static void _invoke(String method, [Object? arguments]) =>
      unawaited(_call(method, arguments));

  static Future<Object?> _call(String method, [Object? arguments]) =>
      channel.invokeMethod<Object?>(method, arguments).catchError((Object e) {
        debugPrint('chat: background update failed (${e.runtimeType})');
        return null;
      });

  void dispose() {
    if (_disposed) return;
    final owned = _owned;
    _disposed = true;
    _settle('refused');
    if (!_supported) return;
    session.roomChat.removeListener(_onChat);
    session.removeListener(_onSession);
    WidgetsBinding.instance.removeObserver(this);
    if (!owned) return;
    _owner = null;
    _invoke('close');
  }
}
