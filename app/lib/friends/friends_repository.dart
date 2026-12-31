import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../l10n.dart';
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
  int _refreshVersion = 0;
  bool _disposed = false;

  /// Reloads unless the last load is newer than [minInterval].
  Future<void> refresh({bool force = false}) {
    if (_disposed) return Future.value();
    if (_inFlight != null) {
      // A mutation completed after the current request started. All callers
      // wait for one subsequent request instead of displaying its old result.
      if (force) _refreshVersion++;
      return _inFlight!;
    }
    final at = _loadedAt;
    if (!force && at != null && _now().difference(at) < minInterval) {
      return Future.value();
    }
    return _inFlight = _load();
  }

  Future<void> _load() async {
    // No notify here: refresh() may run during build (didChangeDependencies).
    _loading = true;
    try {
      while (!_disposed) {
        final version = _refreshVersion;
        try {
          final data = await api.friends();
          if (_disposed) return;
          if (version != _refreshVersion) continue;
          _data = data;
          _error = null;
          _loadedAt = _now();
        } catch (_) {
          if (_disposed) return;
          if (version != _refreshVersion) continue;
          _error = appText.friendsCouldntLoadFriendsPullTo;
        }
        return;
      }
    } finally {
      // Completion listeners may themselves request a refresh.
      _inFlight = null;
      _loading = false;
      _notify();
    }
  }

  /// Adds a friend by code. Returns a message to show either way.
  Future<({bool ok, String message})> add(String code) async {
    final c = code.trim().toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
    if (c.isEmpty) {
      return (ok: false, message: appText.friendsEnterAFriendCodeFirst);
    }
    try {
      final r = await api.addFriend(c);
      await refresh(force: true);
      return (
        ok: true,
        message: r.accepted
            ? appText.friendsYouAndNameAreNow(r.name)
            : appText.friendsRequestSentToName(r.name),
      );
    } on ApiException catch (e) {
      return (ok: false, message: errorMessage(e));
    } catch (_) {
      return (ok: false, message: appText.commonCouldntReachYapcornTryAgain);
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
      return e.status == 404
          ? appText.friendsThatsChangedAlready
          : errorMessage(e);
    } catch (_) {
      return appText.commonCouldntReachYapcornTryAgain;
    }
  }

  /// A friendly message for an /api/friends error response.
  static String errorMessage(ApiException e) {
    String? code;
    try {
      code = (jsonDecode(e.body) as Map<String, dynamic>)['error'] as String?;
    } catch (_) {}
    return switch (code) {
      'bad_code' => appText.friendsFriendCodesAre7Letters,
      'not_found' when e.status == 404 => appText.friendsNoOneHasThatCode,
      'blocked' => appText.friendsYouBlockedThemUnblockThem,
      'self' => appText.friendsThatsYourOwnCode,
      'friend_limit' => appText.friendsFriendListIsFull200,
      'too_many_requests' => appText.friendsTooManyRequestsWaitingTry,
      _ => appText.friendsSomethingWentWrongTryAgain,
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
