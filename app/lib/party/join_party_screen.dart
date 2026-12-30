import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'party_screen.dart';

/// A room preview. Watching in another app never requires linking an account.
class JoinPartyScreen extends StatefulWidget {
  const JoinPartyScreen({super.key, required this.api, required this.party});
  final ApiClient api;
  final PartyInfo party;

  StreamingApp? get service {
    final mediaId = party.mediaId;
    if (mediaId == null) {
      final appId = party.appId;
      return appId == null ? null : StreamingApp.forRoom(appId);
    }
    final companion = CompanionApp.forMediaId(mediaId);
    return companion == null
        ? StreamingApp.youtube
        : StreamingApp.forRoom(companion.appId);
  }

  @override
  State<JoinPartyScreen> createState() => _JoinPartyScreenState();
}

/// An invite remains open while its preview or the room replacing it is open.
class JoinPartyRoute extends MaterialPageRoute<void> {
  JoinPartyRoute({
    required ApiClient api,
    required PartyInfo party,
    required this.accountGeneration,
  }) : super(
         builder: (_) => JoinPartyScreen(api: api, party: party),
       );

  // The account may change between pushing this route and its first frame.
  final int accountGeneration;
  Future<void>? _roomClosed;

  Future<void> show(BuildContext context) async {
    await Navigator.of(context).push(this);
    await _roomClosed;
  }
}

class _JoinPartyScreenState extends State<JoinPartyScreen> {
  bool _voice = false;
  AppPrefs? _prefs;
  int? _accountGeneration;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prefs = PrefsScope.of(context);
    _prefs ??= prefs;
    final route = ModalRoute.of(context);
    _accountGeneration ??= route is JoinPartyRoute
        ? route.accountGeneration
        : prefs.accountGeneration;
  }

  bool _isCurrentAccount(AppPrefs prefs) =>
      identical(prefs, _prefs) &&
      prefs.roomsAllowed &&
      prefs.accountGeneration == _accountGeneration;

  @override
  void initState() {
    super.initState();
    widget.api.voiceEnabled().catchError((Object _) => false).then((on) {
      if (mounted) setState(() => _voice = on && widget.party.voiceOn);
    });
  }

  void _dismissPreview() {
    // Join can replace this route before the old controls leave the tree.
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.maybePop(context);
  }

  void _join() {
    if (!mounted) return;
    final prefs = PrefsScope.of(context);
    final preview = ModalRoute.of(context);
    // A queued tap can outlive the account or arrive during dismissal.
    // Check both before saving history or replacing the current route.
    if (!_isCurrentAccount(prefs) || preview?.isCurrent != true) return;
    prefs.rememberRoom(widget.party.id, widget.party.title);
    final generation = prefs.accountGeneration;
    final roomClosed = Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) {
          if (!prefs.roomsAllowed || prefs.accountGeneration != generation) {
            return const AccountEndedRoom();
          }
          return PartyScreen(
            api: widget.api,
            code: widget.party.id,
            title: widget.party.title,
            app: widget.service ?? StreamingApp.youtube,
            chatOn: widget.party.chatOn,
            voiceOn: widget.party.voiceOn,
          );
        },
      ),
    );
    if (preview is JoinPartyRoute) preview._roomClosed = roomClosed;
  }

  @override
  Widget build(BuildContext context) {
    final current = _isCurrentAccount(PrefsScope.of(context));
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canExit = Navigator.canPop(context);
    return Scaffold(
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 20, 4),
                  child: Row(
                    children: [
                      if (canExit) BackButton(onPressed: _dismissPreview),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Room preview',
                            style: theme.textTheme.titleLarge,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!current)
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Semantics(
                        liveRegion: true,
                        child: const Text(
                          'Your account changed. Reopen the invite to join.',
                        ),
                      ),
                    ),
                  )
                else ...[
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _RoomTicket(party: widget.party, app: widget.service),
                          const SizedBox(height: 20),
                          Row(
                            children: [
                              Icon(
                                Icons.mic_off_rounded,
                                color: colors.tertiary,
                                size: 22,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'You’ll join with your microphone off.',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_voice || !widget.party.chatOn) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 16,
                              runSpacing: 4,
                              children: [
                                if (_voice)
                                  Text(
                                    'VOICE AVAILABLE',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.secondary,
                                    ),
                                  ),
                                if (!widget.party.chatOn)
                                  Text(
                                    'CHAT OFF',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PrimaryPill(
                          label: 'Join watch room',
                          icon: Icons.play_arrow_rounded,
                          onPressed: _join,
                        ),
                        if (canExit) ...[
                          const SizedBox(height: 6),
                          TextButton(
                            onPressed: _dismissPreview,
                            child: const Text('Maybe later'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RoomTicket extends StatelessWidget {
  const _RoomTicket({required this.party, required this.app});
  final PartyInfo party;
  final StreamingApp? app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final service = app;
    final title = PrefsScope.of(context).roomLabel(party.id, party.title);
    // Keep the room identity above the fixed actions on short displays.
    final compact = MediaQuery.sizeOf(context).height < 600;
    final description = switch (service?.playsInApp) {
      _ when service == StreamingApp.unknown => 'Update this app to open it from here. You can still join and follow the host’s countdown.',
      true => 'Watch here. The host controls playback for everyone.',
      false =>
        'Open ${service!.name} separately. Press Play yourself when the host’s countdown ends.',
      null => 'Join to see what the host picks.',
    };
    // Private previews omit identity. A legacy creator ID is neither a
    // display name nor proof of who currently has the remote.
    return Material(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Image.asset(
                service?.playsInApp == true
                    ? 'assets/images/train.webp'
                    : 'assets/images/rooftop-cinema.jpg',
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => ColoredBox(
                  color: colors.surfaceContainerHigh,
                  child: Icon(
                    Icons.local_movies_outlined,
                    color: colors.primary,
                    size: 42,
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, compact ? 10 : 22, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!compact) ...[
                  Text(
                    'YOUR INVITATION',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.primary,
                      letterSpacing: 1.4,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: compact
                        ? theme.textTheme.titleLarge
                        : theme.textTheme.displayMedium,
                  ),
                ),
                SizedBox(height: compact ? 4 : 12),
                Text(
                  'ROOM ${party.id}',
                  style: SyncRoom.monoSmall(colors.onSurfaceVariant)
                      .copyWith(letterSpacing: 1.2),
                ),
              ],
            ),
          ),
          CustomPaint(
            size: const Size.fromHeight(24),
            painter: _Perforation(
              theme.scaffoldBackgroundColor,
              colors.outline,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (service != null &&
                    MediaQuery.textScalerOf(context).scale(14) < 22) ...[
                  ExcludeSemantics(child: AppBadge(service)),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        service == null
                            ? 'Waiting for the host’s selection'
                            : service == StreamingApp.unknown
                            ? 'Watching on a newer app'
                            : 'Watching on ${service.name}',
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 5),
                      Text(
                        description,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A single paint pass keeps the ticket notches aligned with the dashed seam.
class _Perforation extends CustomPainter {
  const _Perforation(this.background, this.line);
  final Color background;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.height / 2;
    final paint = Paint()..color = background;
    canvas.drawCircle(Offset(0, radius), radius, paint);
    canvas.drawCircle(Offset(size.width, radius), radius, paint);
    paint.color = line;
    for (var x = radius + 5; x + 6 < size.width - radius; x += 11) {
      canvas.drawLine(Offset(x, radius), Offset(x + 6, radius), paint);
    }
  }

  @override
  bool shouldRepaint(_Perforation oldDelegate) =>
      oldDelegate.background != background || oldDelegate.line != line;
}
