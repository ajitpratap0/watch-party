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
      return appId == null ? null : StreamingApp.byId(appId);
    }
    final companion = CompanionApp.forMediaId(mediaId);
    if (companion != null) return StreamingApp.byId(companion.appId);
    return mediaId.contains(':') ? null : StreamingApp.youtube;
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

  void _join() {
    if (!mounted) return;
    final prefs = PrefsScope.of(context);
    // Navigator previews can outlive the account shell. Check before saving
    // history or replacing any route, even if auth changed before a rebuild.
    if (!_isCurrentAccount(prefs)) return;
    prefs.rememberRoom(widget.party.id, widget.party.title);
    final preview = ModalRoute.of(context);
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
    if (!_isCurrentAccount(PrefsScope.of(context))) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: AmbientBackdrop(
          child: Column(
            children: [
              const GlassHeader(leading: BackTitle('Join watch party')),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(SyncRoom.pageMargin),
                    child: Text(
                      'Your account changed. Reopen the invite to join.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final app = widget.service;
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: s.onSurfaceVariant,
    );
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackdrop(
        child: Column(
          children: [
            const GlassHeader(leading: BackTitle('Join watch party')),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  SyncRoom.pageMargin,
                  SyncRoom.gutterXl,
                  SyncRoom.pageMargin,
                  SyncRoom.gutterXl,
                ),
                children: [
                  _RoomCard(party: widget.party, app: app, voice: _voice),
                  const SizedBox(height: SyncRoom.section),
                  Text(
                    app == null
                        ? 'Join the crew'
                        : app.playsInApp
                        ? 'Watch in SyncRoom'
                        : 'Watch in your ${app.name} app',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: SyncRoom.gutterSm),
                  Text(
                    app == null
                        ? 'Join now to see what the host picks.'
                        : app.playsInApp
                        ? 'YouTube plays here. SyncRoom follows the host’s '
                              'playback position automatically.'
                        : 'Use your own ${app.name} account. Open the title from '
                              'the room and press play at the end of the shared countdown.',
                    style: muted,
                  ),
                  if (app != null && !app.playsInApp) ...[
                    const SizedBox(height: SyncRoom.gutterLg),
                    GlassCard(
                      radius: SyncRoom.radiusXl,
                      child: Row(
                        children: [
                          AppBadge(app),
                          const SizedBox(width: SyncRoom.gutterMd),
                          Expanded(
                            child: Text(
                              'Use the room clock to check your position. '
                              'Pause or skip ahead in ${app.name} to catch up.',
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            GlassDock(
              child: SizedBox(
                width: double.infinity,
                child: PrimaryPill(
                  label: 'Join watch room',
                  icon: Icons.play_arrow,
                  onPressed: _join,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RoomCard extends StatelessWidget {
  const _RoomCard({
    required this.party,
    required this.app,
    required this.voice,
  });
  final PartyInfo party;
  final StreamingApp? app;
  final bool voice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return GlassCard(
      radius: SyncRoom.radius2xl,
      borderColor: s.primary.withValues(alpha: 0.22),
      color: s.surfaceContainerLow,
      padding: const EdgeInsets.all(SyncRoom.gutterXl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: SyncRoom.gutterSm,
              runSpacing: SyncRoom.gutterSm,
              children: [
                StatusPill('ROOM ${party.id}', tone: PillTone.primary),
                if (app != null) AppTag(app!),
              ],
            ),
          ),
          const SizedBox(height: SyncRoom.gutterXl),
          Text(
            PrefsScope.of(context).roomLabel(party.id, party.title),
            style: theme.textTheme.displayMedium,
          ),
          const SizedBox(height: SyncRoom.gutterSm),
          Text(
            app == null
                ? 'Waiting for the host’s selection'
                : 'Watching on ${app!.name}',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: s.onSurfaceVariant,
            ),
          ),
          if (voice) ...[
            const SizedBox(height: SyncRoom.gutterMd),
            Divider(color: s.outlineVariant.withValues(alpha: 0.5)),
            const SizedBox(height: SyncRoom.gutterMd),
            const StatusPill(
              'VOICE AVAILABLE',
              tone: PillTone.mint,
              icon: Icons.mic,
            ),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'You choose when to join voice. Your microphone stays off until then.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: s.onSurfaceVariant,
                height: 1.5,
              ),
            ),
          ],
          if (!party.chatOn) ...[
            const SizedBox(height: SyncRoom.gutterMd),
            const StatusPill('CHAT OFF', icon: Icons.chat_bubble_outline),
          ],
        ],
      ),
    );
  }
}
