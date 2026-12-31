// FCM registration tokens: see FirebasePushMessaging.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../links/invite_links.dart';

/// What a party push carries (see server/src/push.ts): a title and body to
/// show, and `data` {type, partyId, url}.
class PushPayload {
  const PushPayload({this.type, this.partyId, this.url, this.title, this.body});

  /// From an FCM message's data and notification.
  factory PushPayload.fromMessage(RemoteMessage m) => PushPayload.fromData(
    m.data,
    title: m.notification?.title,
    body: m.notification?.body,
  );

  factory PushPayload.fromData(
    Map<String, dynamic> data, {
    String? title,
    String? body,
  }) {
    String? str(String k) => data[k] is String ? data[k] as String : null;
    return PushPayload(
      type: str('type'),
      partyId: str('partyId'),
      url: str('url'),
      title: title,
      body: body,
    );
  }

  /// "invite" or "party_started".
  final String? type;
  final String? partyId;
  final String? url;
  final String? title;
  final String? body;

  /// The party to open: the invite link's code, else a well-formed partyId.
  /// Null for anything that isn't a party push.
  String? get joinCode {
    final u = url == null ? null : Uri.tryParse(url!);
    final fromLink = u == null ? null : inviteCodeFrom(u);
    if (fromLink != null) return fromLink;
    final id = partyId?.trim().toUpperCase();
    return id != null && isPartyCode(id) ? id : null;
  }
}

bool _isAllowed(AuthorizationStatus status) =>
    status == AuthorizationStatus.authorized ||
    status == AuthorizationStatus.provisional;

/// The slice of FirebaseMessaging the app uses, so tests can fake it.
abstract class PushMessaging {
  Future<String?> getToken();
  Stream<String> get onTokenRefresh;

  /// Ends delivery to the current token. Offline this fails, and
  /// [finishTokenDeletion] tries again.
  Future<void> deleteToken();

  /// Completes a [deleteToken] that never got through, also after a restart.
  Future<void> finishTokenDeletion();

  /// Asks to show notifications (Android 13+ / iOS). True when allowed.
  Future<bool> requestPermission();

  /// Reads current authorization without displaying a permission prompt.
  Future<AuthorizationStatus> getAuthorizationStatus();

  /// The notification that launched the app from terminated, if any.
  Future<PushPayload?> initialMessage();

  /// Notifications tapped while the app was in the background.
  Stream<PushPayload> get onOpened;

  /// Messages that arrive while the app is in the foreground.
  Stream<PushPayload> get onForeground;
}

/// Uses FCM registration tokens (getToken/onTokenRefresh), which the
/// Worker's HTTP v1 `message.token` sends target. firebase_messaging 17
/// deprecates them in favour of Installation-ID registration (register /
/// onRegistered); move over once the server targets FIDs.
class FirebasePushMessaging implements PushMessaging {
  FirebasePushMessaging([FirebaseMessaging? messaging])
    : _m = messaging ?? FirebaseMessaging.instance;
  final FirebaseMessaging _m;

  // Device-local prompt history; deliberately independent of account and token.
  static const _permissionHandledKey = 'push_permission_handled';
  Future<bool>? _permissionRequest;

  // Survives a restart, so an offline sign-out still ends delivery later.
  static const _deletionOwedKey = 'push_token_deletion_owed';
  static const _deletionLimit = Duration(seconds: 30);
  Future<void>? _deletion;

  /// Never returns a token that a previous account's sign-out has to delete.
  @override
  Future<String?> getToken() async {
    await finishTokenDeletion();
    return _m.getToken();
  }

  @override
  Stream<String> get onTokenRefresh => _m.onTokenRefresh
      .asyncMap<String?>((token) async {
        if (_deletion == null && !await _deletionOwed()) return token;
        // A deletion still to finish takes this token with it. Get the next one.
        try {
          return await getToken();
        } catch (e) {
          debugPrint('push: refreshed token unavailable (${e.runtimeType})');
          return null;
        }
      })
      .where((token) => token != null)
      .cast<String>();
  @override
  Future<void> deleteToken() =>
      _deletion ??= _deleteToken().whenComplete(() => _deletion = null);

  Future<void> _deleteToken() async {
    SharedPreferences? preferences;
    try {
      preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_deletionOwedKey, true);
    } catch (e) {
      // Still delete now. Only a retry after a restart is lost.
      debugPrint('push: deletion history unavailable (${e.runtimeType})');
    }
    // A stalled deletion must not hold up every later registration.
    await _m.deleteToken().timeout(_deletionLimit);
    await preferences?.remove(_deletionOwedKey);
  }

  @override
  Future<void> finishTokenDeletion() async {
    if (_deletion case final pending?) return pending;
    if (await _deletionOwed()) await deleteToken();
  }

  Future<bool> _deletionOwed() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return preferences.getBool(_deletionOwedKey) == true;
    } catch (e) {
      // Storage trouble must not block registration.
      debugPrint('push: deletion history unavailable (${e.runtimeType})');
      return false;
    }
  }

  @override
  Future<bool> requestPermission() {
    final pending = _permissionRequest;
    if (pending != null) return pending;
    final request = _requestPermission();
    _permissionRequest = request;
    return request.whenComplete(() {
      if (identical(_permissionRequest, request)) _permissionRequest = null;
    });
  }

  Future<bool> _requestPermission() async {
    final status = await getAuthorizationStatus();
    if (_isAllowed(status)) return true;
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_permissionHandledKey) == true) return false;
    // Write before the OS call: it may interrupt or restart this process.
    // If history cannot be saved, leave recovery to phone Settings.
    if (!await preferences.setBool(_permissionHandledKey, true)) return false;
    if (status == AuthorizationStatus.deniedPermanently) return false;
    // Android can report denied before the first request. The durable history,
    // rather than denial alone, decides whether this is a first-time prompt.
    return _isAllowed((await _m.requestPermission()).authorizationStatus);
  }

  @override
  Future<AuthorizationStatus> getAuthorizationStatus() async {
    final status = (await _m.getNotificationSettings()).authorizationStatus;
    if (_isAllowed(status)) {
      try {
        final preferences = await SharedPreferences.getInstance();
        if (preferences.getBool(_permissionHandledKey) != true) {
          await preferences.setBool(_permissionHandledKey, true);
        }
      } catch (e) {
        // Storage trouble must not hide a current grant or block registration.
        debugPrint('push: permission history unavailable (${e.runtimeType})');
      }
    }
    return status;
  }

  @override
  Future<PushPayload?> initialMessage() async {
    final m = await _m.getInitialMessage();
    return m == null ? null : PushPayload.fromMessage(m);
  }

  @override
  Stream<PushPayload> get onOpened =>
      FirebaseMessaging.onMessageOpenedApp.map(PushPayload.fromMessage);
  @override
  Stream<PushPayload> get onForeground =>
      FirebaseMessaging.onMessage.map(PushPayload.fromMessage);
}

/// Push notifications for party invites.
///
/// - Registers this device's FCM token with the Worker once signed in and
///   allowed to notify, and again whenever FCM rotates it; [unregister]
///   removes it before sign-out.
/// - Asks for notification permission the first time you're in a room
///   ([requestPermissionOnce]), never on launch.
/// - A tapped notification queues its party on [links], the same path as an
///   opened invite link; foreground messages go to [foreground] for an
///   in-app banner.
class PushService with WidgetsBindingObserver {
  PushService({
    required this.api,
    required this.messaging,
    required this.links,
    String? platform,
    this.signOutLookupTimeout = const Duration(seconds: 2),
    this.signOutTimeout = const Duration(seconds: 5),
    this.registrationLookupTimeout = const Duration(seconds: 2),
  }) : platform = platform ?? _platformName();

  final ApiClient api;
  final PushMessaging messaging;
  final InviteLinks links;
  final String platform;

  /// Maximum wait for the current device token during sign-out cleanup.
  final Duration signOutLookupTimeout;

  /// Maximum wait for the whole sign-out cleanup, such as when offline.
  final Duration signOutTimeout;

  /// Limits authorization and token reads so later recovery can try again.
  final Duration registrationLookupTimeout;
  Future<String?>? _tokenLookup;
  Future<void>? _lookupRegistration;
  Future<void>? _recovery;

  final _foreground = StreamController<PushPayload>.broadcast();

  /// Party pushes received while the app is open.
  Stream<PushPayload> get foreground => _foreground.stream;

  final _subs = <StreamSubscription<Object?>>[];
  StreamSubscription<String>? _refreshSub;
  String? _token;
  String? _userId;
  bool _asked = false;
  bool _disposed = false;
  bool _launchExpired = false;
  bool _observingLifecycle = false;
  int _authGeneration = 0;
  int _tokenVersion = 0;
  int _lookupVersion = 0;
  int _lookupTokenVersion = 0;
  final _registeredTokens = <String>{};
  Future<void> _registration = Future.value();

  bool _current(int generation) =>
      !_disposed && _userId != null && generation == _authGeneration;

  Future<void> _ordered(Future<void> Function() operation) {
    final next = _registration.then((_) => operation()).catchError((Object e) {
      debugPrint('push: operation failed (${e.runtimeType})');
    });
    _registration = next;
    return next;
  }

  Future<void> _cancelRefresh(Future<void>? cancelled) async {
    try {
      await cancelled;
    } catch (e) {
      debugPrint('push: refresh cancellation failed (${e.runtimeType})');
    }
  }

  /// The token last registered with the server.
  String? get registeredToken => _token;

  /// Starts listening for taps and foreground messages. Call once at launch.
  Future<void> start() async {
    if (!_observingLifecycle) {
      WidgetsBinding.instance.addObserver(this);
      _observingLifecycle = true;
    }
    _subs
      ..add(messaging.onOpened.listen(_open))
      ..add(
        messaging.onForeground.listen((p) {
          if (p.joinCode != null) _foreground.add(p);
        }),
      );
    unawaited(_finishTokenDeletion());
    try {
      final initial = await messaging.initialMessage();
      if (_disposed || _launchExpired) return;
      final code = initial?.joinCode;
      if (code != null) links.open(code, fromLaunch: true);
    } catch (e) {
      debugPrint('push: no initial message (${e.runtimeType})');
    }
  }

  void _open(PushPayload p) {
    final code = p.joinCode;
    if (code != null) links.open(code);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_disposed) {
      unawaited(_finishTokenDeletion());
      unawaited(_recoverRegistration());
    }
  }

  Future<void> _recoverRegistration() {
    if (_disposed || _userId == null) return Future.value();
    final existing = _recovery;
    if (existing != null) return existing;
    final operation = _recoverForAccount(_authGeneration, _tokenVersion);
    _recovery = operation;
    return operation.whenComplete(() {
      if (identical(_recovery, operation)) _recovery = null;
    });
  }

  Future<void> _recoverForAccount(int generation, int version) async {
    if (!await _allowed()) return;
    if (!_current(generation) || version != _tokenVersion) return;
    await _lookupAndRegister(generation, retryPending: true);
  }

  /// Whether this phone may show notifications now. Android 12 and older
  /// allow them without asking.
  Future<bool> _allowed() async {
    try {
      return _isAllowed(
        await messaging.getAuthorizationStatus().timeout(
          registrationLookupTimeout,
        ),
      );
    } catch (e) {
      debugPrint('push: authorization unavailable (${e.runtimeType})');
      return false;
    }
  }

  Future<void> _finishTokenDeletion() async {
    try {
      await messaging.finishTokenDeletion();
    } catch (e) {
      debugPrint('push: token deletion still owed (${e.runtimeType})');
    }
  }

  /// Signed in as [userId] (null: signed out). Registers the token for a new
  /// user who allows notifications, and again when FCM rotates it.
  Future<void> onAuthChanged(String? userId) async {
    if (_disposed) return;
    if (userId == _userId) {
      if (_asked) await _recoverRegistration();
      return;
    }
    // First sign-in can complete a cold start. Leaving that account cannot.
    if (_userId != null) _launchExpired = true;
    _userId = userId;
    _token = null;
    _tokenLookup = null;
    _lookupRegistration = null;
    _recovery = null;
    final generation = ++_authGeneration;
    final previous = _refreshSub;
    _refreshSub = null;
    await _cancelRefresh(previous?.cancel());
    if (!_current(generation)) return;
    _refreshSub = messaging.onTokenRefresh.listen((token) {
      unawaited(_registerRefreshed(token, generation, ++_tokenVersion));
    });
    if (await _allowed()) await _lookupAndRegister(generation);
  }

  Future<void> _registerRefreshed(
    String token,
    int generation,
    int version,
  ) async {
    if (!await _allowed() || version != _tokenVersion) return;
    await _register(token, generation);
  }

  Future<void> _lookupAndRegister(int generation, {bool retryPending = false}) {
    if (!_current(generation)) return Future.value();
    final existing = _lookupRegistration;
    if (existing != null) {
      if (!retryPending) return existing;
      final version = _lookupTokenVersion;
      return existing.then<void>((_) async {
        // A refresh owns the newer token even while its PUT is still pending.
        // A successful lookup already registered and attempted its cleanup.
        if (!_current(generation) ||
            version != _tokenVersion ||
            _token != null) {
          return;
        }
        await _lookupAndRegister(generation);
      });
    }
    final operation = _performTokenLookup(generation);
    _lookupRegistration = operation;
    return operation.whenComplete(() {
      if (identical(_lookupRegistration, operation)) _lookupRegistration = null;
    });
  }

  Future<void> _performTokenLookup(int generation) async {
    final version = _tokenVersion;
    _lookupTokenVersion = version;
    final lookupVersion = ++_lookupVersion;
    bool currentLookup() =>
        _current(generation) &&
        version == _tokenVersion &&
        lookupVersion == _lookupVersion;
    final lookup = Future<String?>.sync(messaging.getToken);
    _tokenLookup = lookup;
    var expired = false;
    final received = lookup.then((token) {
      // Expiring the wait must not discard a merely slow launch token. Only a
      // newer lookup, refresh, account or disposal supersedes that result.
      if (expired && token != null && currentLookup()) {
        unawaited(_register(token, generation));
      }
      return token;
    });
    try {
      final t = await received.timeout(
        registrationLookupTimeout,
        onTimeout: () {
          expired = true;
          return null;
        },
      );
      if (t != null && currentLookup()) {
        await _register(t, generation);
      }
    } catch (e) {
      // iOS without APNs set up, no Play services, offline: push just stays off.
      debugPrint('push: no token (${e.runtimeType})');
    } finally {
      if (identical(_tokenLookup, lookup)) _tokenLookup = null;
    }
  }

  Future<void> _register(String token, int generation) => _ordered(() async {
    if (!_current(generation)) return;
    try {
      if (token != _token) await api.registerDevice(token, platform);
      // Keep accepted tokens even if sign-out started during the request.
      // Its queued cleanup must remove every registration before auth is lost.
      _registeredTokens.add(token);
      if (_current(generation)) {
        _token = token;
        for (final previous
            in _registeredTokens.where((t) => t != token).toList()) {
          if (!_current(generation)) return;
          await _forget(previous);
        }
      }
    } catch (e) {
      // A lost response or server failure can follow a successful write.
      // Keep that token for sign-out cleanup without claiming it registered.
      if (e is! ApiException || e.status >= 500) {
        _registeredTokens.add(token);
      }
      debugPrint('push: registration failed (${e.runtimeType})');
    }
  });

  Future<void> _forget(String token) async {
    try {
      await api.unregisterDevice(token);
      _registeredTokens.remove(token);
    } catch (e) {
      // ApiClient already treats a missing device as removed. Keep other
      // unsuccessful removals so a later cleanup can retry them.
      debugPrint('push: unregister failed (${e.runtimeType})');
    }
  }

  /// Removes this device from the signed-in account. Call before sign-out,
  /// while the ID token still works. Also deletes the token itself, so that
  /// nothing reaches this phone if the server can't be told.
  Future<void> unregister() async {
    _launchExpired = true;
    final lookup = _userId == null || _registeredTokens.isNotEmpty
        ? null
        : (_tokenLookup ?? Future<String?>.sync(messaging.getToken));
    final discovery = _discoverForCleanup(lookup);
    _userId = null;
    final generation = ++_authGeneration;
    _tokenLookup = null;
    _lookupRegistration = null;
    _recovery = null;
    _token = null;
    // Attach the error handler now, before this waits behind a pending PUT.
    final cancelled = _cancelRefresh(_refreshSub?.cancel());
    _refreshSub = null;
    final removed = _ordered(() async {
      await cancelled;
      // The server can retain a registration from a previous app process.
      // Discover that token before auth is lost, even if launch lookup is pending.
      final current = await discovery;
      if (_disposed || generation != _authGeneration) return;
      if (current != null && _registeredTokens.isEmpty) {
        _registeredTokens.add(current);
      }
      for (final token in _registeredTokens.toList()) {
        await _forget(token);
      }
    });
    // Outside the queue, where a stalled registration could hold it up.
    final deleted = discovery.then((_) async {
      // A new account already owns this token on the server.
      if (_disposed || generation != _authGeneration) return;
      try {
        await messaging.deleteToken();
      } catch (e) {
        debugPrint('push: token deletion failed (${e.runtimeType})');
      }
    });
    await Future.wait([removed, deleted]).timeout(
      signOutTimeout,
      onTimeout: () {
        debugPrint('push: sign-out cleanup is taking too long');
        return const [];
      },
    );
  }

  Future<String?> _discoverForCleanup(Future<String?>? lookup) async {
    try {
      return await lookup?.timeout(signOutLookupTimeout, onTimeout: () => null);
    } catch (e) {
      debugPrint('push: cleanup token unavailable (${e.runtimeType})');
      return null;
    }
  }

  /// Asks for notification permission once per app run, after the user has
  /// been in a room (so the prompt makes sense).
  Future<void> requestPermissionOnce() async {
    if (_disposed) return;
    if (_asked) return _recoverRegistration();
    _asked = true;
    final generation = _authGeneration;
    try {
      final allowed = await messaging.requestPermission();
      if (allowed && _current(generation)) {
        // A resume read started before this prompt may still report denial.
        // Let it finish, then read the grant rather than reusing its snapshot.
        await _recovery;
        if (_current(generation)) await _recoverRegistration();
      }
    } catch (e) {
      debugPrint('push: permission request failed (${e.runtimeType})');
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _authGeneration++;
    if (_observingLifecycle) WidgetsBinding.instance.removeObserver(this);
    for (final s in _subs) {
      s.cancel();
    }
    unawaited(_cancelRefresh(_refreshSub?.cancel()));
    _foreground.close();
  }

  static String _platformName() {
    if (kIsWeb) return 'web';
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'android',
      TargetPlatform.iOS => 'ios',
      _ => 'other',
    };
  }
}

/// Makes the [PushService] reachable from rooms (for the permission prompt).
/// Absent in tests and on platforms without push.
class PushScope extends InheritedWidget {
  const PushScope({super.key, required this.push, required super.child});
  final PushService push;

  static PushService? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PushScope>()?.push;

  @override
  bool updateShouldNotify(PushScope old) => old.push != push;
}

/// Shows a banner with a Join button when a party push arrives while the
/// app is open. Join goes through [links], like a tapped notification.
class PushBanner extends StatefulWidget {
  const PushBanner({
    super.key,
    required this.messages,
    required this.links,
    required this.child,
  });
  final Stream<PushPayload> messages;
  final InviteLinks links;
  final Widget child;

  @override
  State<PushBanner> createState() => _PushBannerState();
}

class _PushBannerState extends State<PushBanner> {
  StreamSubscription<PushPayload>? _sub;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _banner;
  ScaffoldMessengerState? _bannerMessenger;
  bool Function()? _bannerVisible;
  PushPayload? _pending;
  int _generation = 0;
  int? _bannerGeneration;
  bool _closing = false;
  bool _active = true;

  @override
  void initState() {
    super.initState();
    _sub = widget.messages.listen(_show);
  }

  @override
  void didUpdateWidget(PushBanner old) {
    super.didUpdateWidget(old);
    if (old.messages != widget.messages || old.links != widget.links) {
      _generation++;
      _pending = null;
      final generation = _bannerGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (generation != null) _retireBanner(generation);
      });
    }
    if (old.messages != widget.messages) {
      _sub?.cancel();
      _sub = widget.messages.listen(_show);
    }
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _active = true;
  }

  @override
  void dispose() {
    _generation++;
    _pending = null;
    _sub?.cancel();
    final generation = _bannerGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != null) _retireBanner(generation);
    });
    super.dispose();
  }

  void _show(PushPayload p) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (p.joinCode == null || messenger == null) return;
    _generation++;
    _pending = p;
    if (_banner != null) {
      _retireBanner();
      return;
    }
    _showPending(messenger);
  }

  void _retireBanner([int? generation]) {
    if (generation != null && generation != _bannerGeneration) return;
    // A queued invitation must never dismiss somebody else's snackbar.
    if (_closing ||
        _bannerMessenger?.mounted != true ||
        _bannerVisible?.call() != true) {
      return;
    }
    _closing = true;
    _banner?.close();
  }

  void _showPending(ScaffoldMessengerState messenger) {
    final p = _pending!;
    _pending = null;
    final generation = _generation;
    _bannerGeneration = generation;
    _bannerMessenger = messenger;
    final code = p.joinCode!;
    BuildContext? bannerContext;
    _bannerVisible = () => bannerContext?.mounted == true;
    // Queued alerts may still carry names or room titles from older Workers.
    final title = p.type == 'party_started'
        ? appText.pushAWatchPartyHasStarted
        : appText.pushYoureInvitedToAWatch;
    final text = appText.pushTitleOpenYapcornToJoin(title);
    _banner = messenger.showSnackBar(
      SnackBar(
        content: Builder(
          builder: (context) {
            bannerContext = context;
            // It may have waited behind an unrelated message while newer
            // invitations arrived. Retire it only once it becomes visible.
            if (!_active || !mounted || generation != _generation) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _retireBanner(generation);
              });
              // Queued banners outlive their account's widget. Never render
              // the previous account's invitation while retiring its entry.
              return const SizedBox.shrink();
            }
            return Row(
              children: [
                Expanded(child: Text(text)),
                SnackBarAction(
                  label: context.text.commonJoin,
                  onPressed: () {
                    if (_active && mounted && generation == _generation) {
                      widget.links.open(code);
                    }
                  },
                ),
              ],
            );
          },
        ),
        duration: const Duration(seconds: 8),
        persist: MediaQuery.accessibleNavigationOf(context),
        behavior: SnackBarBehavior.floating,
      ),
    );
    _banner!.closed.then((_) {
      _banner = null;
      _bannerGeneration = null;
      _bannerMessenger = null;
      _bannerVisible = null;
      _closing = false;
      if (mounted && _pending != null) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger != null) _showPending(messenger);
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
