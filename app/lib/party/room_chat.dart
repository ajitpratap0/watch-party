import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../sync/protocol.dart';

/// A line in the chat stream that isn't a message ("Priya joined").
class RoomEvent {
  const RoomEvent(this.at, this.text);
  final int at;
  final String text;
}

/// Keep the index with the same revision as the list builder. A keyed row
/// can move when a message arrives or a local event drops out of the buffer.
class ChatTimeline {
  ChatTimeline._(Iterable<Object> items) : rows = List.unmodifiable(items);
  final List<Object> rows;
  late final _indices = <String, int>{
    for (final (index, row) in rows.indexed)
      if (row is ChatMessage) row.id: index,
  };

  int? indexOfMessage(String id) => _indices[id];
}

/// Received chat belongs to one live session. Only the transcript listens to
/// arrivals. Host names, badges and membership still follow the room.
class RoomChat extends ChangeNotifier {
  final _messages = <ChatMessage>[];
  late final List<ChatMessage> messages = UnmodifiableListView(_messages);
  List<RoomEvent> _events = const [];
  ChatTimeline? _ordered;
  @visibleForTesting
  int get orderingCount => _orderingCount;
  int _orderingCount = 0;

  // A cursor alone would count unseen rows skipped by a fling. Keep the
  // outstanding IDs too, bounded by the same in-memory window as the chat.
  final _unseen = <String>{};
  Iterable<ChatMessage> get unread =>
      _messages.where((message) => _unseen.contains(message.id));
  int get unreadCount => _unseen.length;
  String? _lastVisibleId;
  String? get lastVisibleId => _lastVisibleId;
  bool _hasGap = false;
  bool get hasGap => _hasGap;
  int _revision = 0;
  int get revision => _revision;

  void markVisible(Set<String> ids) {
    final before = unreadCount;
    for (final message in _messages) {
      if (ids.contains(message.id)) {
        _unseen.remove(message.id);
        _lastVisibleId = message.id;
      }
    }
    if (unreadCount == before) return;
    _revision++;
    notifyListeners();
  }

  void markDisconnected() {
    _revision++;
    _hasGap = true;
    notifyListeners();
  }

  void _reset() {
    _revision++;
    _unseen.clear();
    _lastVisibleId = null;
    _hasGap = false;
  }

  void add(ChatMessage message) {
    if (_messages.any((item) => item.id == message.id)) return;
    _revision++;
    _unseen.add(message.id);
    _messages.add(message);
    if (_messages.length > 200) {
      _unseen.remove(_messages.removeAt(0).id);
      _hasGap = true;
    }
    // The 201st arrival changes the content without changing its length.
    _ordered = null;
    notifyListeners();
  }

  void clear() {
    _events = const [];
    _ordered = null;
    _reset();
    _messages.clear();
    notifyListeners();
  }

  /// Build one immutable snapshot per displayed revision. Several messages
  /// can arrive before a frame. Events are edited in place by the room.
  ChatTimeline timeline(List<RoomEvent> events) {
    final previous = _ordered;
    if (previous != null && listEquals(events, _events)) return previous;
    _events = List.of(events);
    final entries = [
      for (final m in _messages.reversed) (m.at, m),
      for (final e in events.reversed) (e.at, e),
    ];
    // Stable sort keeps newest arrivals first on ties, then local events.
    assert(() {
      _orderingCount++;
      return true;
    }());
    mergeSort(entries, compare: (a, b) => b.$1.compareTo(a.$1));
    return _ordered = ChatTimeline._(entries.map((e) => e.$2));
  }

  @override
  void dispose() {
    _reset();
    _messages.clear();
    _events = const [];
    _ordered = null;
    super.dispose();
  }
}
