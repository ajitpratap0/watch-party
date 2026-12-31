import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../apps/app_region.dart';
import '../apps/streaming_apps.dart';
import 'pending_creation.dart';

/// A room this phone created or joined, for the home screen's crew row.
class RecentRoom {
  const RecentRoom({required this.code, required this.title});
  final String code;
  final String title;
}

/// Where this person watches titles that play outside Yapcorn.
enum WatchPlace {
  phone(Icons.smartphone_rounded),
  tv(Icons.tv_rounded),
  laptop(Icons.laptop_rounded);

  const WatchPlace(this.icon);

  String get label => switch (this) {
    phone => appText.placePhone,
    tv => appText.placeTv,
    laptop => appText.placeLaptop,
  };
  final IconData icon;

  /// The phone is only the room; another screen plays the title.
  bool get isBigScreen => this != phone;
}

/// Settings and history kept on this phone only.
///
/// The legacy "linked" preference stores saved apps. It conveys no
/// information about account or subscription status.
class AppPrefs extends ChangeNotifier {
  AppPrefs(this._store, {this.detectedRegion = AppRegion.india})
    : pendingCreation = PendingCreation(_store) {
    _linked = {...?_store.getStringList(_kLinked)}
        .where((id) => StreamingApp.byId(id) != null)
        .toSet();
    _joinMuted = _store.getBool(_kJoinMuted) ?? false;
    _autoSync = _store.getBool(_kAutoSync) ?? false;
    _watchPlace = WatchPlace.values
        .where((p) => p.name == _store.getString(_kWatchPlace))
        .firstOrNull;
    _region = AppRegion.values
        .where((r) => r.name == _store.getString(_kRegion))
        .firstOrNull;
  }

  static Future<AppPrefs> load({
    AppRegion detectedRegion = AppRegion.india,
  }) async => AppPrefs(
    await SharedPreferences.getInstance(),
    detectedRegion: detectedRegion,
  );

  static const _kLinked = 'linked_apps';
  static const _kJoinMuted = 'join_muted';
  static const _kAutoSync = 'auto_sync';
  static const _kWatchPlace = 'watch_place';
  static const _kRegion = 'app_region';
  static const _kRecentCodes = 'recent_room_codes';
  static const _kRecentTitles = 'recent_room_titles';
  static const _kRecentHistory = 'recent_room_history';
  static const maxRecent = 8;

  final SharedPreferences _store;
  final PendingCreation pendingCreation;
  late Set<String> _linked;
  late bool _joinMuted;
  late bool _autoSync;
  WatchPlace? _watchPlace;
  AppRegion? _region;

  /// What the phone's settings suggest, used until someone picks a country.
  final AppRegion detectedRegion;
  List<RecentRoom> _recent = [];
  bool _accountBound = false;
  String? _account;
  Future<void> _historyWrites = Future.value();

  /// Capture before async account work and compare before remembering a room.
  int get accountGeneration => pendingCreation.generation;

  /// Unbound screenshot/test callers remain supported; a bound signed-out
  /// installation cannot create or join rooms during account cleanup.
  bool get roomsAllowed => !_accountBound || _account != null;

  /// Bind private history and pending creation before rendering or signing out.
  Future<void> bindAccount(String? account) async {
    final pending = pendingCreation.bindAccount(account);
    if (_accountBound && _account == account) {
      await Future.wait([pending, _waitForHistory()]);
      return;
    }
    final restored = !_accountBound && account != null
        ? _readHistory(account)
        : null;
    final needsCleanup =
        (restored == null && _store.containsKey(_kRecentHistory)) ||
        _store.containsKey(_kRecentCodes) ||
        _store.containsKey(_kRecentTitles);
    _recent = restored ?? [];
    _accountBound = true;
    _account = account;
    notifyListeners();
    await Future.wait([
      pending,
      if (needsCleanup) _persistHistory() else _waitForHistory(),
    ]);
  }

  List<RecentRoom>? _readHistory(String account) {
    try {
      final raw = _store.getString(_kRecentHistory);
      if (raw == null) return null;
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic> ||
          value['version'] != 1 ||
          value['account'] != account ||
          value['rooms'] is! List) {
        return null;
      }
      final rooms = <RecentRoom>[];
      for (final room in value['rooms'] as List) {
        if (room is! Map<String, dynamic> ||
            room['code'] is! String ||
            (room['code'] as String).isEmpty ||
            room['title'] is! String) {
          return null;
        }
        if (rooms.any((r) => r.code == room['code'])) return null;
        rooms.add(RecentRoom(code: room['code'], title: room['title']));
        if (rooms.length > maxRecent) return null;
      }
      return rooms;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persistHistory() {
    final account = _account;
    final generation = accountGeneration;
    // One owner-tagged record keeps codes and titles together. Serialize writes
    // so an older remember cannot finish after account cleanup and restore it.
    final record = account == null || _recent.isEmpty
        ? null
        : jsonEncode({
            'version': 1,
            'account': account,
            'rooms': [
              for (final room in _recent)
                {'code': room.code, 'title': room.title},
            ],
          });
    _historyWrites = _historyWrites.then((_) async {
      if (generation != accountGeneration) return;
      try {
        if (record == null) {
          await _store.remove(_kRecentHistory);
        } else {
          await _store.setString(_kRecentHistory, record);
        }
        // Unowned legacy history must never be inherited by a new account.
        for (final key in [_kRecentCodes, _kRecentTitles]) {
          if (_store.containsKey(key)) await _store.remove(key);
        }
      } catch (_) {
        // Local history persistence is best effort; visible state is already
        // cleared and future restoration still requires the matching owner.
      }
    });
    return _waitForHistory();
  }

  // Keep the ordered cleanup queued even if the platform stalls. A local
  // history write must not keep room creation or sign-out waiting forever.
  Future<void> _waitForHistory() =>
      _historyWrites.timeout(const Duration(seconds: 1), onTimeout: () {});

  /// Whether [app] appears in the saved list. YouTube is always included.
  bool isLinked(StreamingApp app) => app.playsInApp || _linked.contains(app.id);

  List<StreamingApp> get linkedApps => region.allApps.where(isLinked).toList();

  /// Decides which streaming apps are listed first.
  AppRegion get region => _region ?? detectedRegion;

  /// This region's apps, plus any saved from elsewhere.
  List<StreamingApp> get suggestedApps => [
    ...region.apps,
    ...linkedApps.where((app) => !region.apps.contains(app)),
  ];

  Future<void> setRegion(AppRegion region) async {
    _region = region;
    notifyListeners();
    await _store.setString(_kRegion, region.name);
  }

  Future<void> setLinked(StreamingApp app, bool linked) async {
    if (app.playsInApp) return;
    linked ? _linked.add(app.id) : _linked.remove(app.id);
    notifyListeners();
    await _store.setStringList(_kLinked, _linked.toList()..sort());
  }

  /// Join voice muted until you tap unmute.
  bool get joinMuted => _joinMuted;
  Future<void> setJoinMuted(bool v) async {
    _joinMuted = v;
    notifyListeners();
    await _store.setBool(_kJoinMuted, v);
  }

  /// Let the room follow and control streaming apps on this phone. Android
  /// notification access is asked for separately and can be withdrawn anytime.
  bool get autoSync => _autoSync;
  Future<void> setAutoSync(bool v) async {
    _autoSync = v;
    notifyListeners();
    await _store.setBool(_kAutoSync, v);
  }

  /// The last answer to "Where are you watching?", null until asked.
  WatchPlace? get watchPlace => _watchPlace;
  Future<void> setWatchPlace(WatchPlace place) async {
    _watchPlace = place;
    notifyListeners();
    await _store.setString(_kWatchPlace, place.name);
  }

  /// Newest first.
  List<RecentRoom> get recentRooms => List.unmodifiable(_recent);

  // A small local cue, not an invite code. Recompute from existing history so
  // recency changes and app restarts cannot swap same-name room labels.
  static const _roomCues = [
    'Pine',
    'Moon',
    'Lake',
    'Cedar',
    'Cloud',
    'Fern',
    'Maple',
    'River',
    'Star',
    'Willow',
    'Dune',
    'Coral',
    'Meadow',
    'Oak',
    'Hill',
    'Dawn',
  ];

  static const _collisionCues = [
    'Blue',
    'Gold',
    'Silver',
    'Green',
    'Violet',
    'Amber',
    'Coral',
    'Rose',
  ];

  static String _roomCue(String code) {
    var value = 0;
    for (final unit in code.codeUnits) {
      value = ((value * 31) ^ unit) & 0x7fffffff;
    }
    return _roomCues[value % _roomCues.length];
  }

  /// Reuse a local cue only for the same known room and current title.
  String roomLabel(String code, String title) {
    for (final room in _recent) {
      if (room.code == code && room.title == title) {
        return recentRoomLabel(room);
      }
    }
    return title;
  }

  /// Same label on Home and Friends, without exposing a room's private code.
  String recentRoomLabel(RecentRoom room) {
    // Keep the former "New party" cue stable alongside both Home actions.
    final reserved = {
      'New party',
      'Start party',
      'Join with code',
      appText.homeStartParty,
      appText.homeJoinWithCode,
    };
    // Sorting makes collision resolution independent of recency and restart.
    final used = {...reserved, ..._recent.map((r) => r.title)};
    final rooms = [..._recent]..sort((a, b) => a.code.compareTo(b.code));
    final labels = <String, String>{};
    for (final current in rooms) {
      final matching = _recent.where((r) => r.title == current.title);
      if (matching.length < 2 && !reserved.contains(current.title)) {
        labels[current.code] = current.title;
        continue;
      }
      var label = _cuedRoomLabel(current);
      while (used.contains(label)) {
        label = '${_roomCue(current.code)} · $label';
      }
      used.add(label);
      labels[current.code] = label;
    }
    if (!_recent.any((r) => r.code == room.code && r.title == room.title)) {
      return room.title;
    }
    return labels[room.code]!;
  }

  String _cuedRoomLabel(RecentRoom room) {
    final matching = _recent.where((r) => r.title == room.title).toList();
    final cue = _roomCue(room.code);
    final collisions = matching.where((r) => _roomCue(r.code) == cue).toList()
      ..sort((a, b) => a.code.compareTo(b.code));
    final index = collisions.indexWhere((r) => r.code == room.code);
    // Valid history has at most maxRecent entries. A stale caller must still
    // get a safe label if its room has disappeared from the current history.
    final adjective =
        collisions.length > 1 && index >= 0 && index < _collisionCues.length
        ? '${_collisionCues[index]} '
        : '';
    return '$adjective$cue · ${room.title}';
  }

  /// Forget a shortcut on this phone. The room and membership are untouched.
  Future<void> forgetRoom(String code) async {
    if (!_recent.any((room) => room.code == code)) return;
    _recent = _recent.where((room) => room.code != code).toList();
    notifyListeners();
    if (_accountBound) await _persistHistory();
  }

  Future<void> rememberRoom(String code, String title) async {
    if (_accountBound && _account == null) return;
    _recent = [
      RecentRoom(code: code, title: title),
      ..._recent.where((r) => r.code != code),
    ].take(maxRecent).toList();
    notifyListeners();
    if (_accountBound) await _persistHistory();
  }
}

/// Makes [AppPrefs] reachable from any screen and rebuilds on change.
class PrefsScope extends InheritedNotifier<AppPrefs> {
  const PrefsScope({super.key, required AppPrefs prefs, required super.child})
    : super(notifier: prefs);

  static AppPrefs of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PrefsScope>()!.notifier!;
}
