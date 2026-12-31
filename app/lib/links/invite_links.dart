import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../build_config.dart';
import '../party/room_flow.dart';
import '../ui/glass.dart';

/// Where invite links live: the Worker serves `/j/<code>` landing pages and
/// the App Links / Universal Links files for this host.
/// Override with --dart-define=INVITE_BASE=https://...
const inviteBase = String.fromEnvironment(
  'INVITE_BASE',
  defaultValue: androidBeta
      ? betaOrigin
      : 'https://watch-party.watchparty-f3678.workers.dev',
);

/// Party codes: 8 chars from the server's alphabet (no 0/O, 1/I/L).
bool isPartyCode(String s) => _code.hasMatch(s);
final _code = RegExp(r'^[2-9ABCDEFGHJKMNPQRSTUVWXYZ]{8}$');

/// The share link for a party: `<inviteBase>/j/<CODE>`.
Uri inviteUri(String code) =>
    Uri.parse(inviteBase).replace(path: '/j/${code.trim().toUpperCase()}');

/// The party code in an invite link (`https://<invite host>/j/<code>`), or
/// null for anything else. Codes are matched case-insensitively.
String? inviteCodeFrom(Uri uri, {Uri? base}) {
  final b = base ?? Uri.parse(inviteBase);
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (uri.host.toLowerCase() != b.host.toLowerCase()) return null;
  try {
    final segs = uri.pathSegments.toList();
    // Accept one trailing slash without collapsing malformed route separators.
    if (segs.isNotEmpty && segs.last.isEmpty) segs.removeLast();
    if (segs.length != 2 || segs[0] != 'j') return null;
    final code = segs[1].toUpperCase();
    return _code.hasMatch(code) ? code : null;
  } on FormatException {
    // Uri.parse can succeed before pathSegments decodes invalid UTF-8.
    return null;
  }
}

/// Share sheet text omits room titles, which may contain personal information.
String inviteMessage(String code) =>
    appText.inviteMessage('${inviteUri(code)}');

/// Opens the system share sheet with the party's invite link.
Future<void> shareInvite(String code) => SharePlus.instance.share(
  ShareParams(
    text: inviteMessage(code),
    subject: appText.inviteLinksYapcornInvitation,
  ),
);

/// Party codes from opened invite links, kept until someone signed in can
/// act on them. Links that arrive while signed out wait here until sign-in.
class InviteLinks {
  InviteLinks(Stream<Uri> links, {Uri? base}) {
    _sub = links.listen((uri) {
      final code = inviteCodeFrom(uri, base: base);
      if (code != null) open(code);
    });
  }

  /// Listens to App Links (the stream also carries the launch link).
  factory InviteLinks.fromPlatform() => InviteLinks(AppLinks().uriLinkStream);

  // Observe the navigator hosting the join flow, including routes above home.
  final _navigation = _InviteNavigationObserver();

  /// Register with the app navigator to cancel lookups on manual navigation.
  NavigatorObserver get navigatorObserver => _navigation;

  late final StreamSubscription<Uri> _sub;
  bool _receivedInvite = false;

  /// The code waiting to be joined, if any.
  final pending = ValueNotifier<String?>(null);

  /// Queues a party code from elsewhere (a tapped push notification), to be
  /// joined the same way as an opened link.
  void open(String code, {bool fromLaunch = false}) {
    // A cold-start notification can resolve after a more recent tap, even
    // after the join flow has consumed the newer code and cleared pending.
    if (fromLaunch && _receivedInvite) return;
    final c = code.trim().toUpperCase();
    if (!_code.hasMatch(c)) return;
    _receivedInvite = true;
    pending.value = c;
  }

  /// Takes the waiting code, so it's joined once.
  String? take() {
    final c = pending.value;
    pending.value = null;
    return c;
  }

  void dispose() {
    _sub.cancel();
    pending.dispose();
    _navigation.dispose();
  }
}

class _InviteNavigationObserver extends NavigatorObserver with ChangeNotifier {
  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    notifyListeners();
  }
}

/// Wraps the signed-in app: whenever an invite code is waiting, opens the
/// usual join flow for it. Being mounted only when signed in is what makes
/// a link opened before sign-in continue after it.
class InviteLinkJoiner extends StatefulWidget {
  const InviteLinkJoiner({
    super.key,
    required this.links,
    required this.api,
    required this.child,
  });
  final InviteLinks links;
  final ApiClient api;
  final Widget child;

  @override
  State<InviteLinkJoiner> createState() => _InviteLinkJoinerState();
}

class _InviteLinkJoinerState extends State<InviteLinkJoiner> {
  int _request = 0;
  String? _lookingUp;
  bool _routeWasCurrent = true;
  final _openCodes = <String>{};

  @override
  void initState() {
    super.initState();
    widget.links.pending.addListener(_check);
    widget.links._navigation.addListener(_cancelLookup);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observeRoute();
  }

  void _cancelLookup() {
    // The preview we open clears _lookingUp before pushing its own route.
    if (_lookingUp == null) return;
    _request++;
    _setLookingUp(null);
  }

  void _setLookingUp(String? code) {
    if (_lookingUp == code) return;
    if (mounted) setState(() => _lookingUp = code);
  }

  void _observeRoute() {
    final current = ModalRoute.of(context)?.isCurrent ?? true;
    if (_routeWasCurrent && !current) _cancelLookup();
    _routeWasCurrent = current;
  }

  @override
  void didUpdateWidget(InviteLinkJoiner old) {
    super.didUpdateWidget(old);
    if (old.links != widget.links) {
      _request++;
      _lookingUp = null;
      old.links.pending.removeListener(_check);
      old.links._navigation.removeListener(_cancelLookup);
      widget.links.pending.addListener(_check);
      widget.links._navigation.addListener(_cancelLookup);
      WidgetsBinding.instance.addPostFrameCallback((_) => _check());
    }
  }

  @override
  void dispose() {
    widget.links.pending.removeListener(_check);
    widget.links._navigation.removeListener(_cancelLookup);
    super.dispose();
  }

  Future<void> _check() async {
    if (!mounted || widget.links.pending.value == null) return;
    // A new tap can arrive before the route coverage rebuild.
    _observeRoute();
    final code = widget.links.take()!;
    if (code == _lookingUp) return;
    final request = ++_request;
    _setLookingUp(null);
    if (RoomFlow.returnTo(context, code) || _openCodes.contains(code)) return;
    _setLookingUp(code);
    final route = ModalRoute.of(context);
    final startedCurrent = route?.isCurrent ?? true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    var opened = false;
    var retry = false;
    try {
      final error = await RoomFlow.join(
        context,
        widget.api,
        code,
        isCurrent: () =>
            mounted &&
            request == _request &&
            (!startedCurrent || route?.isCurrent != false),
        onOpened: () {
          opened = true;
          _setLookingUp(null);
          _openCodes.add(code);
        },
        onUnreachable: () => retry = true,
      );
      if (mounted && request == _request && error != null) {
        messenger?.showSnackBar(
          retry ? _retryBar(error, code) : SnackBar(content: Text(error)),
        );
      }
    } finally {
      if (request == _request) _setLookingUp(null);
      if (opened) _openCodes.remove(code);
    }
  }

  /// The link is gone from the screen by now, so keep a way back to it.
  SnackBar _retryBar(String error, String code) => SnackBar(
    content: Text(error),
    duration: const Duration(seconds: 10),
    persist: MediaQuery.accessibleNavigationOf(context),
    action: SnackBarAction(
      label: appText.friendsRetry,
      onPressed: () {
        if (mounted) widget.links.open(code);
      },
    ),
  );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      widget.child,
      if (_lookingUp != null && ModalRoute.isCurrentOf(context) != false)
        const PositionedDirectional(
          top: 0,
          start: 0,
          end: 0,
          child: _OpeningInvite(),
        ),
    ],
  );
}

/// On slow data the lookup takes seconds, with only Home to look at.
class _OpeningInvite extends StatelessWidget {
  const _OpeningInvite();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Center(
          heightFactor: 1,
          child: Material(
            color: theme.colorScheme.surfaceContainerHigh,
            elevation: 3,
            borderRadius: Glass.pill,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        context.text.inviteLinksOpeningYourInvite,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
