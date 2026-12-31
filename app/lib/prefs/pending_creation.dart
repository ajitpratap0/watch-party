import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../apps/companion.dart';
import '../apps/streaming_apps.dart';

typedef CreationSettings = (String, String, bool, bool);

/// One short-lived retry intent. Never stores tokens, media links or room IDs.
class PendingCreation {
  PendingCreation(this._store, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static const storageKey = 'pending_room_creation';
  static const lifetime = Duration(minutes: 15);
  final SharedPreferences _store;
  final DateTime Function() _now;
  String? _account;
  bool _bound = false;
  int _generation = 0;
  String? _discardedKey;

  String? get account => _account;
  int get generation => _generation;

  // The preference cache updates synchronously. Give the platform a chance
  // to persist it without letting a stalled write block creation or logout.
  Future<void> _persist(Future<bool> Function() write) async {
    try {
      await write().timeout(const Duration(seconds: 1));
    } catch (_) {
      // Recovery across a process restart is best effort.
    }
  }

  /// Called for the initial account and every auth transition, before sign-out.
  Future<void> bindAccount(String? account) async {
    if (_bound && _account == account) return;
    _bound = true;
    _account = account;
    _generation++;
    final record = _read();
    if (_store.containsKey(storageKey) &&
        (account == null || record?['account'] != account)) {
      if (record?['key'] case final String key) _discardedKey = key;
      await _persist(() => _store.remove(storageKey));
    }
  }

  Map<String, dynamic>? _read({bool requireFresh = true}) {
    try {
      final raw = _store.getString(storageKey);
      if (raw == null) return null;
      final record = jsonDecode(raw);
      if (record is! Map<String, dynamic> ||
          record['version'] != 1 ||
          record['account'] is! String ||
          record['origin'] is! String ||
          record['settings'] is! List ||
          record['created'] is! int ||
          record['key'] is! String ||
          _discardedKey == record['key'] ||
          !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(record['key'] as String)) {
        return null;
      }
      final age = _now().millisecondsSinceEpoch - (record['created'] as int);
      if (requireFresh && (age < 0 || age >= lifetime.inMilliseconds)) {
        return null;
      }
      return record;
    } catch (_) {
      return null;
    }
  }

  /// Returns visible settings only; callers must still ask the host to retry.
  ({String key, CreationSettings settings})? restore(Uri base) {
    final record = _read();
    if (_account == null ||
        record?['account'] != _account ||
        record?['origin'] != base.origin) {
      return null;
    }
    if (record?['settings'] case [
      final String title,
      final String appId,
      final bool chat,
      final bool voice,
    ]) {
      final app = StreamingApp.byId(appId);
      if (title.isEmpty ||
          title != title.trim() ||
          title.length > 512 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(title) ||
          app == null ||
          (!app.playsInApp &&
              app != StreamingApp.file &&
              CompanionApp.forAppId(appId) == null)) {
        return null;
      }
      return (
        key: record!['key'] as String,
        settings: (title, appId, chat, voice),
      );
    }
    return null;
  }

  Future<String> begin(Uri base, CreationSettings settings) async {
    final account = _account;
    if (account == null) throw StateError('No account for persistent retry');
    final values = [settings.$1, settings.$2, settings.$3, settings.$4];
    final prior = _read();
    final record =
        prior != null &&
            prior['account'] == account &&
            prior['origin'] == base.origin &&
            jsonEncode(prior['settings']) == jsonEncode(values)
        ? prior
        : <String, dynamic>{
            'version': 1,
            'account': account,
            'origin': base.origin,
            'settings': values,
            'created': _now().millisecondsSinceEpoch,
            'key': newKey(),
          };
    await _persist(() => _store.setString(storageKey, jsonEncode(record)));
    return record['key'] as String;
  }

  static String newKey() {
    final random = Random.secure();
    return base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
  }

  // Expiry prevents starting a new retry. A response to a request already
  // in flight still belongs to this screen until another intent replaces it.
  bool isCurrent(int generation, String key) =>
      generation == _generation && _read(requireFresh: false)?['key'] == key;

  /// A late response must not discard a newer intent.
  Future<void> clear({String? key}) async {
    final record = _read(requireFresh: false);
    if (key != null && record?['key'] != key) return;
    if (record?['key'] case final String discarded) _discardedKey = discarded;
    await _persist(() => _store.remove(storageKey));
  }
}
