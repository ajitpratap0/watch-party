import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../apps/streaming_apps.dart';
import 'pending_creation.dart';

/// A room this phone created or joined, for the home screen's crew row.
class RecentRoom {
  const RecentRoom({required this.code, required this.title});
  final String code;
  final String title;
}

/// Settings and history kept on this phone only.
///
/// The legacy "linked" preference stores saved apps. It conveys no
/// information about account or subscription status.
class AppPrefs extends ChangeNotifier {
  AppPrefs(this._store) : pendingCreation = PendingCreation(_store) {
    _linked = {...?_store.getStringList(_kLinked)}
        .where((id) => StreamingApp.byId(id) != null)
        .toSet();
    _joinMuted = _store.getBool(_kJoinMuted) ?? false;
    final codes = _store.getStringList(_kRecentCodes) ?? const [];
    final titles = _store.getStringList(_kRecentTitles) ?? const [];
    _recent = [
      for (var i = 0; i < codes.length && i < titles.length; i++)
        RecentRoom(code: codes[i], title: titles[i]),
    ];
  }

  static Future<AppPrefs> load() async =>
      AppPrefs(await SharedPreferences.getInstance());

  static const _kLinked = 'linked_apps';
  static const _kJoinMuted = 'join_muted';
  static const _kRecentCodes = 'recent_room_codes';
  static const _kRecentTitles = 'recent_room_titles';
  static const maxRecent = 8;

  final SharedPreferences _store;
  final PendingCreation pendingCreation;
  late Set<String> _linked;
  late bool _joinMuted;
  late List<RecentRoom> _recent;

  /// Whether [app] appears in the saved list. YouTube is always included.
  bool isLinked(StreamingApp app) => app.playsInApp || _linked.contains(app.id);

  List<StreamingApp> get linkedApps =>
      StreamingApp.all.where(isLinked).toList();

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

  /// Newest first.
  List<RecentRoom> get recentRooms => List.unmodifiable(_recent);

  Future<void> rememberRoom(String code, String title) async {
    _recent = [
      RecentRoom(code: code, title: title),
      ..._recent.where((r) => r.code != code),
    ].take(maxRecent).toList();
    notifyListeners();
    await _store.setStringList(_kRecentCodes, [
      for (final r in _recent) r.code,
    ]);
    await _store.setStringList(_kRecentTitles, [
      for (final r in _recent) r.title,
    ]);
  }
}

/// Makes [AppPrefs] reachable from any screen and rebuilds on change.
class PrefsScope extends InheritedNotifier<AppPrefs> {
  const PrefsScope({super.key, required AppPrefs prefs, required super.child})
    : super(notifier: prefs);

  static AppPrefs of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PrefsScope>()!.notifier!;
}
