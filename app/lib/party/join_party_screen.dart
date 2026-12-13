import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../apps/streaming_apps.dart';
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'party_screen.dart';

/// Figma "Join watch party": a room preview, then link the room's app
/// (step 1 of 2) or go straight to "You're ready to join" (step 2 of 2).
class JoinPartyScreen extends StatefulWidget {
  const JoinPartyScreen({
    super.key,
    required this.api,
    required this.party,
    this.app = StreamingApp.youtube,
  });
  final ApiClient api;
  final PartyInfo party;

  /// The app the room watches on. Rooms play YouTube until companion mode
  /// for other apps exists on the server.
  final StreamingApp app;

  @override
  State<JoinPartyScreen> createState() => _JoinPartyScreenState();
}

/// An invite remains open while its preview or the room replacing it is open.
class JoinPartyRoute extends MaterialPageRoute<void> {
  JoinPartyRoute({required ApiClient api, required PartyInfo party})
    : super(
        builder: (_) => JoinPartyScreen(api: api, party: party),
      );

  Future<void>? _roomClosed;

  Future<void> show(BuildContext context) async {
    await Navigator.of(context).push(this);
    await _roomClosed;
  }
}

class _JoinPartyScreenState extends State<JoinPartyScreen> {
  bool _voice = false;

  @override
  void initState() {
    super.initState();
    widget.api.voiceEnabled().catchError((Object _) => false).then((on) {
      if (mounted) setState(() => _voice = on);
    });
  }

  void _join() {
    final prefs = PrefsScope.of(context);
    prefs.rememberRoom(widget.party.id, widget.party.title);
    final preview = ModalRoute.of(context);
    final roomClosed = Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => PartyScreen(
          api: widget.api,
          code: widget.party.id,
          title: widget.party.title,
          app: widget.app,
        ),
      ),
    );
    if (preview is JoinPartyRoute) preview._roomClosed = roomClosed;
  }

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final app = widget.app;
    final ready = prefs.isLinked(app);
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
            GlassHeader(
              leading: const BackTitle('Join watch party'),
              trailing: StatusPill(
                ready ? 'STEP 2 OF 2' : 'STEP 1 OF 2',
                tone: ready ? PillTone.mint : PillTone.primary,
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(SyncRoom.pageMargin),
                children: [
                  _RoomCard(party: widget.party, app: app, voice: _voice),
                  const SizedBox(height: SyncRoom.section),
                  Text(
                    ready
                        ? 'You’re ready to join'
                        : 'Connect ${app.name} to watch',
                    style: theme.textTheme.headlineMedium,
                  ),
                  const SizedBox(height: SyncRoom.gutterSm),
                  Text(
                    ready
                        ? (app.playsInApp
                              ? 'This room plays on ${app.name} right inside '
                                    'SyncRoom. Join when you’re ready.'
                              : 'Your ${app.name} account is linked. Join '
                                    'when you’re ready.')
                        : 'This room is watching on ${app.name}. Link your own '
                              'account to sync playback with the crew.',
                    style: muted,
                  ),
                  const SizedBox(height: SyncRoom.gutterLg),
                  GlassCard(
                    color: s.surfaceContainerLow.withValues(alpha: 0.8),
                    child: Row(
                      children: [
                        AppBadge(app),
                        const SizedBox(width: SyncRoom.gutterMd),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                app.name,
                                style: theme.textTheme.titleMedium,
                              ),
                              Text(
                                ready
                                    ? (app.playsInApp
                                          ? 'Ready • plays in SyncRoom'
                                          : 'Account linked')
                                    : 'Not connected',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: ready
                                      ? s.secondary
                                      : s.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (ready)
                          Icon(Icons.check_circle, color: s.secondary, size: 20)
                        else
                          const StatusPill('REQUIRED', tone: PillTone.warn),
                      ],
                    ),
                  ),
                  const SizedBox(height: SyncRoom.gutterXl),
                  GlassCard(
                    color: Colors.transparent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: SyncRoom.gutterLg,
                      vertical: SyncRoom.gutterSm,
                    ),
                    child: Column(
                      children: [
                        _Step(
                          n: '01',
                          label: 'Connect ${app.name}',
                          state: ready ? 'LINKED' : 'CURRENT',
                          done: ready,
                        ),
                        const Divider(height: 1, color: Glass.ring),
                        _Step(
                          n: '02',
                          label: 'Join the watch room',
                          state: ready ? 'CURRENT' : 'NEXT',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: SyncRoom.section),
                  Text(
                    ready
                        ? 'Pick up with the crew'
                        : 'Come right back to this room',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    ready
                        ? 'Playback syncs to the crew’s current position when '
                              'you join.'
                        : 'After linking ${app.name}, you’ll return here to '
                              'join ${widget.party.title}.',
                    style: muted,
                  ),
                ],
              ),
            ),
            GlassDock(
              child: SizedBox(
                width: double.infinity,
                child: ready
                    ? PrimaryPill(
                        label: 'Join watch room',
                        icon: Icons.play_arrow,
                        onPressed: _join,
                      )
                    : PrimaryPill(
                        label: 'Connect ${app.name}',
                        onPressed: () => prefs.setLinked(app, true),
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
  final StreamingApp app;
  final bool voice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return GlassCard(
      radius: SyncRoom.radius2xl,
      borderColor: s.outline.withValues(alpha: 0.5),
      color: s.surfaceContainerLowest.withValues(alpha: 0.6),
      padding: const EdgeInsets.all(SyncRoom.gutterLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusPill('ROOM ${party.id}', tone: PillTone.mint),
              const Spacer(),
              AppTag(app),
            ],
          ),
          const SizedBox(height: SyncRoom.gutterMd),
          Text(party.title, style: theme.textTheme.displayMedium),
          const SizedBox(height: 4),
          Text(
            'Watching on ${app.name}',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: s.onSurfaceVariant,
            ),
          ),
          if (voice) ...[
            const SizedBox(height: SyncRoom.gutterMd),
            const StatusPill('VOICE ON', tone: PillTone.mint, icon: Icons.mic),
          ],
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({
    required this.n,
    required this.label,
    required this.state,
    this.done = false,
  });
  final String n;
  final String label;
  final String state;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final color = done
        ? s.secondary
        : state == 'CURRENT'
        ? s.primary
        : s.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          Text(n, style: SyncRoom.monoSmall(color)),
          const SizedBox(width: SyncRoom.gutterMd),
          Expanded(child: Text(label, style: theme.textTheme.labelLarge)),
          Text(state, style: SyncRoom.monoSmall(color).copyWith(fontSize: 11)),
        ],
      ),
    );
  }
}
