import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../files/local_video.dart';
import '../prefs/app_prefs.dart';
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
    if (isFileId(mediaId)) return StreamingApp.file;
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
    final canExit = Navigator.canPop(context);
    final size = MediaQuery.sizeOf(context);
    // Phones held sideways show the room and its details side by side.
    final split = size.height < 600 && Layout.twoPane(size.width, context);
    // On a phone the button waits under the thumb; a tablet keeps it close.
    final roomy = size.width >= 600 && size.height >= 700;
    final card = _RoomCard(party: widget.party, app: widget.service);
    final details = GroupCard(
      indent: 70,
      children: [
        const ListRow(
          leading: IconTile(Icons.mic_off_rounded),
          title: 'You’ll join with your microphone off',
          subtitle: 'Unmute from the room when you’re ready',
        ),
        if (_voice)
          const ListRow(
            leading: IconTile(Icons.graphic_eq_rounded),
            title: 'Voice is on in this room',
            subtitle: 'Join in whenever you like',
          ),
        if (!widget.party.chatOn)
          const ListRow(
            leading: IconTile(Icons.speaker_notes_off_outlined),
            title: 'Chat is off in this room',
          ),
      ],
    );
    final Widget content = split
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card),
              const SizedBox(width: 16),
              Expanded(child: details),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [card, const SizedBox(height: 16), details],
          );
    return Scaffold(
      body: AmbientSafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: split ? 960 : 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                BackTitle(
                  'Room preview',
                  showBack: canExit,
                  onBack: _dismissPreview,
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
                    fit: roomy ? FlexFit.loose : FlexFit.tight,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: content,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                    child: PrimaryPill(
                      label: 'Join watch room',
                      icon: Icons.play_arrow_rounded,
                      onPressed: _join,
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

/// The room, and where it plays. Enough to decide before anyone sees you.
class _RoomCard extends StatelessWidget {
  const _RoomCard({required this.party, required this.app});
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
      _ when service == StreamingApp.file => 'Open your own copy of the video. The host controls playback for everyone.',
      true => 'Watch here. The host controls playback for everyone.',
      false =>
        'Open ${service!.name} separately. Press Play yourself when the host’s countdown ends.',
      null => 'Join to see what the host picks.',
    };
    // Private previews omit identity. A legacy creator ID is neither a
    // display name nor proof of who currently has the remote.
    return GlassCard(
      padding: EdgeInsets.zero,
      radius: 28,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            AspectRatio(
              aspectRatio: 2,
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
            padding: EdgeInsets.fromLTRB(20, compact ? 14 : 18, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // On a short screen with large text the room itself comes first.
                if (!compact ||
                    MediaQuery.textScalerOf(context).scale(14) <= 18) ...[
                  Text(
                    'You’re invited to',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: compact
                        ? theme.textTheme.titleLarge
                        : theme.textTheme.headlineMedium,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Room ${party.id}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            indent: 20,
            endIndent: 20,
            color: colors.onSurface.withValues(alpha: .06),
          ),
          ListRow(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
            leading:
                service != null &&
                    MediaQuery.textScalerOf(context).scale(14) < 22
                ? ExcludeSemantics(child: AppBadge(service))
                : null,
            title: service == null
                ? 'Waiting for the host’s selection'
                : service == StreamingApp.unknown
                ? 'Watching on a newer app'
                : service == StreamingApp.file
                ? 'Everyone plays their own copy'
                : 'Watching on ${service.name}',
            subtitle: description,
          ),
        ],
      ),
    );
  }
}
