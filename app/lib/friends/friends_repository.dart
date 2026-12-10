import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import 'friend_models.dart';

/// Holds the friends list and talks to /api/friends. The screen decides
/// when to refresh; this keeps refreshes at most one per [minInterval]
/// unless forced (pull-to-refresh, or after a change).
class FriendsRepository extends ChangeNotifier {
  FriendsRepository(
    this.api, {
    this.minInterval = const Duration(seconds: 30),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final ApiClient api;
  final Duration minInterval;
  final DateTime Function() _now;

  FriendsData? _data;
  FriendsData? get data => _data;

  /// Last load error, shown until the next good load.
  String? _error;
  String? get error => _error;

  bool _loading = false;
  bool get loading => _loading;

  DateTime? _loadedAt;
  Future<void>? _inFlight;
  bool _disposed = false;

  /// Reloads unless the last load is newer than [minInterval].
  Future<void> refresh({bool force = false}) {
    if (_inFlight != null) return _inFlight!;
    final at = _loadedAt;
    if (!force && at != null && _now().difference(at) < minInterval) {
      return Future.value();
    }
    return _inFlight = _load().whenComplete(() => _inFlight = null);
  }

  Future<void> _load() async {
    // No notify here: refresh() may run during build (didChangeDependencies).
    _loading = true;
    try {
      _data = await api.friends();
      _error = null;
      _loadedAt = _now();
    } catch (e) {
      _error = 'Couldn’t load friends. Pull to try again.';
    } finally {
      _loading = false;
      _notify();
    }
  }

  /// Adds a friend by code. Returns a message to show either way.
  Future<({bool ok, String message})> add(String code) async {
    final c = code.trim().toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
    if (c.isEmpty) return (ok: false, message: 'Enter a friend code first');
    try {
      final r = await api.addFriend(c);
      await refresh(force: true);
      return (
        ok: true,
        message: r.accepted
            ? 'You and ${r.name} are now friends'
            : 'Request sent to ${r.name}',
      );
    } on ApiException catch (e) {
      return (ok: false, message: errorMessage(e));
    } catch (_) {
      return (ok: false, message: 'Couldn’t reach SyncRoom. Try again.');
    }
  }

  Future<String?> accept(String userId) =>
      _change(() => api.acceptFriend(userId));

  /// Decline, cancel or unfriend.
  Future<String?> remove(String userId) =>
      _change(() => api.removeFriend(userId));

  Future<String?> _change(Future<void> Function() call) async {
    try {
      await call();
      await refresh(force: true);
      return null;
    } on ApiException catch (e) {
      await refresh(force: true);
      // Someone else got there first (they cancelled, or it was accepted).
      return e.status == 404 ? 'That’s changed already' : errorMessage(e);
    } catch (_) {
      return 'Couldn’t reach SyncRoom. Try again.';
    }
  }

  /// A friendly message for an /api/friends error response.
  static String errorMessage(ApiException e) {
    String? code;
    try {
      code = (jsonDecode(e.body) as Map<String, dynamic>)['error'] as String?;
    } catch (_) {}
    return switch (code) {
      'bad_code' => 'Friend codes are 7 letters and numbers',
      'not_found' when e.status == 404 => 'No one has that code',
      'self' => 'That’s your own code',
      'friend_limit' => 'Friend list is full (200 max)',
      'too_many_requests' => 'Too many requests waiting. Try again later.',
      _ => 'Something went wrong. Try again.',
    };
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
