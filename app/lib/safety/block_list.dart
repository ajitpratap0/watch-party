import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../sync/protocol.dart';

/// The people this account has blocked. Loads on demand; until a load
/// succeeds [loaded] is false and nobody counts as blocked.
class BlockList extends ChangeNotifier {
  BlockList(this.api);
  final ApiClient api;

  final _people = <String, Member>{};
  bool _loaded = false;
  bool _disposed = false;
  int _changes = 0;
  Future<void>? _loading;

  bool get loaded => _loaded;
  List<Member> get people => List.unmodifiable(_people.values);
  Set<String> get ids => _people.keys.toSet();
  bool contains(String id) => _people.containsKey(id);

  /// Throws when the list can't be fetched, so a screen can offer a retry.
  Future<void> load() =>
      _loading ??= _load().whenComplete(() => _loading = null);

  Future<void> _load() async {
    while (!_disposed) {
      final before = _changes;
      final people = await api.blockedPeople();
      // A block made while this was on its way is missing from the answer.
      if (before != _changes) continue;
      _people
        ..clear()
        ..addEntries(people.map((m) => MapEntry(m.id, m)));
      _loaded = true;
      _notify();
      return;
    }
  }

  /// [roomCode]: the room you share, so your own room turns them away now.
  Future<void> block(Member person, {String? roomCode}) async {
    await api.blockPerson(person.id, roomCode: roomCode);
    _changes++;
    _people[person.id] = person;
    _notify();
  }

  Future<void> unblock(String id) async {
    await api.unblockPerson(id);
    _changes++;
    _people.remove(id);
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
