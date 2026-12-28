import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../prefs/app_prefs.dart';

class NetflixDraft {
  const NetflixDraft._(this.ref, this._createdAt);
  final String ref;
  final int _createdAt;
}

/// Native code supplies a sanitized title, never an invitation. The account
/// mapping stays in private app preferences. Only a random lifetime token
/// crosses into the shared container used by the extension.
class NetflixShares extends ChangeNotifier with WidgetsBindingObserver {
  NetflixShares(this._prefs, this._storage, {int Function()? nowMs})
    : _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _request();
    });
    _prefs.addListener(_bind);
    _bind();
  }

  static const _channel = MethodChannel('app.watchparty/netflix_share');
  static const _owner = 'netflix_share_owner';
  static const _lifetime = 600000;
  static final _token = RegExp(r'^[0-9a-f]{32}$');
  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static final _ref = RegExp(r'^[0-9]{5,12}$');

  final AppPrefs _prefs;
  final SharedPreferences _storage;
  final int Function() _now;
  final _seen = <String>{};
  int? _generation;
  String? _scope;
  NetflixDraft? _pending;
  Timer? _expiry;
  bool _reading = false;
  bool _requested = false;
  bool _active =
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  Future<void> _binding = Future.value();

  Future<void> get whenBound => _binding;
  NetflixDraft? get pending => _active && !_reading ? _pending : null;

  String _scopeFor(String account) {
    if (_generation == null) {
      try {
        final owner = _storage.getStringList(_owner);
        if (owner != null &&
            owner.length == 2 &&
            owner.first == account &&
            _token.hasMatch(owner.last)) {
          return owner.last;
        }
      } catch (_) {
        // Corrupt ownership must invalidate any staged share.
      }
    }
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  void _bind() {
    if (_generation == _prefs.accountGeneration) return;
    final account = _prefs.pendingCreation.account;
    final token = account == null ? null : _scopeFor(account);
    _generation = _prefs.accountGeneration;
    _scope = token;
    _requested = false;
    _reading = false;
    _seen.clear();
    _binding = _call('setScope', token).then<void>((_) {});
    unawaited(_saveOwner(account, token));
    _clear();
    _request();
  }

  Future<void> _saveOwner(String? account, String? token) async {
    try {
      if (account == null || token == null) {
        await _storage.remove(_owner);
      } else {
        await _storage.setStringList(_owner, [account, token]);
      }
    } catch (_) {
      // A missing owner on cold start produces a fresh, empty scope.
    }
  }

  Future<Object?> _call(String method, String? token) async {
    try {
      return await _channel
          .invokeMethod<Object?>(method, token)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // The native extension is optional. Manual entry always works.
      return null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_active == active) return;
    _active = active;
    final draft = _pending;
    if (draft != null && !_fresh(draft)) {
      _clear();
    } else if (!active && draft != null) {
      notifyListeners();
    }
    if (active) _request();
  }

  void _request() {
    final scope = _scope;
    if (!_active || scope == null) return;
    _requested = true;
    if (!_reading) unawaited(_drain(scope));
  }

  Future<void> _drain(String scope) async {
    _reading = true;
    if (_pending != null) notifyListeners();
    await _binding;
    while (_scope == scope && _active && _requested) {
      _requested = false;
      final payload = await _call('take', scope);
      if (_scope != scope) return;
      if (payload is! Map || payload.length != 3) continue;
      if (payload case {
        'id': String id,
        'ref': String ref,
        'createdAt': int time,
      }) {
        final draft = NetflixDraft._(ref, time);
        if (!_uuid.hasMatch(id) ||
            !_ref.hasMatch(ref) ||
            !_fresh(draft) ||
            !_seen.add(id.toLowerCase())) {
          continue;
        }
        if (_seen.length > 32) _seen.remove(_seen.first);
        _expiry?.cancel();
        _pending = draft;
        _expiry = Timer(
          Duration(milliseconds: time + _lifetime - _now()),
          _clear,
        );
      }
    }
    if (_scope == scope) {
      _reading = false;
      if (pending != null) notifyListeners();
    }
  }

  bool _fresh(NetflixDraft draft) {
    final age = _now() - draft._createdAt;
    return draft._createdAt >= 0 && age >= 0 && age < _lifetime;
  }

  /// A queued tap must never open or discard a different delivery.
  bool consume(NetflixDraft draft) {
    if (!identical(pending, draft)) return false;
    _clear();
    return _fresh(draft);
  }

  void _clear() {
    _expiry?.cancel();
    if (_pending == null) return;
    _pending = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _scope = null;
    _expiry?.cancel();
    _prefs.removeListener(_bind);
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    super.dispose();
  }
}

class NetflixShareScope extends InheritedNotifier<NetflixShares> {
  const NetflixShareScope({
    super.key,
    required NetflixShares? shares,
    required super.child,
  }) : super(notifier: shares);

  static NetflixShares? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NetflixShareScope>()?.notifier;
}
