import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../api/api_client.dart';
import '../sync/party_client.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../voice/voice_service.dart';
import 'party_session.dart';
import 'player_sync.dart';

/// The live watch party room (SyncRoom "live watch party room" screen).
class PartyScreen extends StatefulWidget {
  const PartyScreen({
    super.key,
    required this.api,
    required this.code,
    required this.title,
  });
  final ApiClient api;
  final String code;
  final String title;

  @override
  State<PartyScreen> createState() => _PartyScreenState();
}

class _PartyScreenState extends State<PartyScreen> {
  late final PartySession session;
  late final YoutubePlayerController player;
  late final PlayerSync sync;
  late final VoiceService voice;
  bool _voiceAvailable = false;
  final _chatInput = TextEditingController();
  final _videoInput = TextEditingController();

  @override
  void initState() {
    super.initState();
    session = PartySession(
      widget.code,
      PartyClient(uri: () => widget.api.partySocketUri(widget.code)),
    );
    player = YoutubePlayerController(
      params: const YoutubePlayerParams(
        showFullscreenButton: true,
        strictRelatedVideos: true,
        // YouTube asks embedded players to identify the app; see the plan's YouTube section.
        origin: 'https://watchparty.app',
      ),
    );
    sync = PlayerSync(session, player);
    voice = VoiceService(api: widget.api, session: session);
    widget.api
        .voiceEnabled()
        .catchError((Object _) => false)
        .then((on) {
          if (mounted) setState(() => _voiceAvailable = on);
        });
  }

  @override
  void dispose() {
    sync.dispose();
    voice.dispose();
    session.dispose();
    player.close();
    _chatInput.dispose();
    _videoInput.dispose();
    super.dispose();
  }

  void _loadVideo() {
    final text = _videoInput.text.trim();
    final id =
        YoutubePlayerController.convertUrlToId(text) ??
        (text.length == 11 ? text : null);
    if (id == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That doesn’t look like a YouTube link')),
      );
      return;
    }
    session.load(id);
    _videoInput.clear();
    FocusScope.of(context).unfocus();
  }

  void _sendChat() {
    session.sendChat(_chatInput.text);
    _chatInput.clear();
  }

  void _showInvite() => showModalBottomSheet<void>(
    context: context,
    builder: (_) => _InviteSheet(code: widget.code),
  );

  void _showStats() => showModalBottomSheet<void>(
    context: context,
    builder: (_) =>
        _StatsSheet(session: session, sync: sync, code: widget.code),
  );

  void _showRemote() => showModalBottomSheet<void>(
    context: context,
    builder: (_) => _RemoteSheet(session: session),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(
            leading: IconButton(
              tooltip: 'Leave room',
              icon: const Icon(Icons.expand_more),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.title, overflow: TextOverflow.ellipsis),
                _SyncStatus(session: session),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Sync stats',
                icon: const Icon(Icons.query_stats),
                onPressed: _showStats,
              ),
              IconButton(
                tooltip: 'Invite',
                icon: const Icon(Icons.person_add),
                onPressed: _showInvite,
              ),
            ],
          ),
          body: LayoutBuilder(
            builder: (context, box) {
              // Keep room for chat: the player takes at most 30% of the
              // height, and the crew bar steps aside while the keyboard is up.
              final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
              final playerHeight = math.min(
                (box.maxWidth - 2 * SyncRoom.pageMargin) * 9 / 16,
                box.maxHeight * 0.3,
              );
              return Column(
                children: [
                  if (session.status != ConnectionStatus.connected)
                    const LinearProgressIndicator(minHeight: 2),
                  SizedBox(
                    height: playerHeight,
                    child: Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          SyncRoom.radius2xl,
                        ),
                        child: YoutubePlayer(controller: player),
                      ),
                    ),
                  ),
                  if (!typing)
                    _CrewBar(session: session, onPassRemote: _showRemote),
                  if (_voiceAvailable && !typing) _VoiceCapsule(voice: voice),
                  if (session.isHost)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        SyncRoom.pageMargin,
                        0,
                        SyncRoom.pageMargin,
                        SyncRoom.gutterSm,
                      ),
                      child: TextField(
                        controller: _videoInput,
                        decoration: InputDecoration(
                          hintText: 'Paste a YouTube link',
                          isDense: true,
                          prefixIcon: const Icon(Icons.link),
                          suffixIcon: IconButton(
                            tooltip: 'Play for everyone',
                            onPressed: _loadVideo,
                            icon: Icon(
                              Icons.play_circle,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                        onSubmitted: (_) => _loadVideo(),
                      ),
                    ),
                  Expanded(child: _ChatList(session: session)),
                  _ChatDock(controller: _chatInput, onSend: _sendChat),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

/// "YouTube • Synced • 00:42:18", ticking once a second.
class _SyncStatus extends StatefulWidget {
  const _SyncStatus({required this.session});
  final PartySession session;

  @override
  State<_SyncStatus> createState() => _SyncStatusState();
}

class _SyncStatusState extends State<_SyncStatus> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = widget.session;
    final connected = s.status == ConnectionStatus.connected;
    final String label;
    if (!connected) {
      label = 'Connecting…';
    } else if (s.state.mediaId == null) {
      label = 'Waiting for the host to pick a video';
    } else {
      final at = formatClock(s.state.expectedPosition(s.serverNow()));
      label = 'YouTube • ${s.state.playing ? 'Synced' : 'Paused'} • $at';
    }
    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: connected ? scheme.secondary : scheme.outline,
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: SyncRoom.monoSmall(scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// Crew avatars with the remote holder marked, plus "Pass remote" for the host.
class _CrewBar extends StatelessWidget {
  const _CrewBar({required this.session, required this.onPassRemote});
  final PartySession session;
  final VoidCallback onPassRemote;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SyncRoom.pageMargin,
        vertical: SyncRoom.gutterMd,
      ),
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final m in session.members)
                    Padding(
                      padding: const EdgeInsets.only(right: SyncRoom.gutterSm),
                      child: Tooltip(
                        message: m.id == session.me?.id
                            ? '${m.name} (you)'
                            : m.name,
                        child: _Avatar(
                          member: m,
                          holdsRemote: m.id == session.hostId,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Text(
            '${session.members.length} watching',
            style: SyncRoom.monoSmall(scheme.onSurfaceVariant),
          ),
          if (session.isHost && session.members.length > 1) ...[
            const SizedBox(width: SyncRoom.gutterSm),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: onPassRemote,
              icon: const Icon(Icons.settings_remote, size: 18),
              label: const Text('Pass remote'),
            ),
          ],
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.member, this.holdsRemote = false});
  final Member member;
  final bool holdsRemote;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = member.name.trim();
    return Container(
      width: 40,
      height: 40,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: holdsRemote ? scheme.secondary : Colors.transparent,
          width: 2,
        ),
      ),
      child: CircleAvatar(
        backgroundColor: scheme.surfaceContainerHigh,
        child: Text(
          name.isEmpty ? '?' : name.substring(0, 1).toUpperCase(),
          style: Theme.of(context).textTheme.labelLarge,
        ),
      ),
    );
  }
}

class _ChatList extends StatelessWidget {
  const _ChatList({required this.session});
  final PartySession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final items = session.chat.reversed.toList();
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: SyncRoom.pageMargin),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final m = items[i];
        final time = TimeOfDay.fromDateTime(
          DateTime.fromMillisecondsSinceEpoch(m.at),
        ).format(context);
        final mine = m.from.id == session.me?.id;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Avatar(member: m.from, holdsRemote: m.from.id == session.hostId),
              const SizedBox(width: SyncRoom.gutterMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            mine ? 'You' : m.from.name,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: mine ? scheme.secondary : scheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: SyncRoom.gutterSm),
                        Text(time, style: SyncRoom.monoSmall(scheme.outline)),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(m.text, style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Floating chat input pill at the bottom of the room.
class _ChatDock extends StatelessWidget {
  const _ChatDock({required this.controller, required this.onSend});
  final TextEditingController controller;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const pill = BorderRadius.all(Radius.circular(999));
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SyncRoom.pageMargin,
          SyncRoom.gutterSm,
          SyncRoom.pageMargin,
          SyncRoom.gutterMd,
        ),
        child: TextField(
          controller: controller,
          textInputAction: TextInputAction.send,
          decoration: InputDecoration(
            hintText: 'Say something',
            fillColor: scheme.surfaceContainerHigh,
            border: const OutlineInputBorder(
              borderRadius: pill,
              borderSide: BorderSide.none,
            ),
            enabledBorder: const OutlineInputBorder(
              borderRadius: pill,
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: pill,
              borderSide: BorderSide(color: scheme.primary),
            ),
            suffixIcon: Padding(
              padding: const EdgeInsets.all(4),
              child: IconButton.filled(
                tooltip: 'Send',
                onPressed: onSend,
                icon: const Icon(Icons.send, size: 18),
              ),
            ),
          ),
          onSubmitted: (_) => onSend(),
        ),
      ),
    );
  }
}

/// "Invite to watch party": the room code to read out or copy.
class _InviteSheet extends StatelessWidget {
  const _InviteSheet({required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SyncRoom.gutterXl,
          0,
          SyncRoom.gutterXl,
          SyncRoom.gutterXl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Invite to watch party', style: theme.textTheme.titleLarge),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'Friends enter this code on their home screen to join.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterXl),
            Container(
              padding: const EdgeInsets.symmetric(vertical: SyncRoom.gutterLg),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
              ),
              child: Text(
                code,
                textAlign: TextAlign.center,
                style: SyncRoom.monoSmall(scheme.onSurface)
                    .copyWith(fontSize: 28, height: 1.2, letterSpacing: 6),
              ),
            ),
            const SizedBox(height: SyncRoom.gutterLg),
            FilledButton.icon(
              icon: const Icon(Icons.content_copy),
              label: const Text('Copy room code'),
              onPressed: () {
                final messenger = ScaffoldMessenger.of(context);
                Clipboard.setData(ClipboardData(text: code));
                Navigator.of(context).pop();
                messenger.showSnackBar(
                  const SnackBar(content: Text('Room code copied')),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// "Pass playback remote": the host picks who controls play, pause and scrub.
class _RemoteSheet extends StatelessWidget {
  const _RemoteSheet({required this.session});
  final PartySession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SyncRoom.gutterXl,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Pass playback remote',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: SyncRoom.gutterSm),
                  Text(
                    'Choose who controls play, pause and scrub.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: SyncRoom.gutterMd),
            for (final m in session.members)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: SyncRoom.gutterXl,
                ),
                leading: _Avatar(
                  member: m,
                  holdsRemote: m.id == session.hostId,
                ),
                title: Text(
                  m.id == session.me?.id ? '${m.name} (you)' : m.name,
                ),
                subtitle: m.id == session.hostId
                    ? const Text('Currently holding remote')
                    : null,
                trailing: m.id == session.hostId
                    ? Text(
                        'ACTIVE',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.secondary,
                        ),
                      )
                    : FilledButton.tonal(
                        onPressed: session.isHost
                            ? () {
                                session.handOver(m.id);
                                Navigator.of(context).pop();
                              }
                            : null,
                        child: const Text('Pass'),
                      ),
              ),
            const SizedBox(height: SyncRoom.gutterMd),
          ],
        ),
      ),
    );
  }
}

/// Live sync numbers for the real-device drift test, with a CSV export.
class _StatsSheet extends StatefulWidget {
  const _StatsSheet({
    required this.session,
    required this.sync,
    required this.code,
  });
  final PartySession session;
  final PlayerSync sync;
  final String code;

  @override
  State<_StatsSheet> createState() => _StatsSheetState();
}

class _StatsSheetState extends State<_StatsSheet> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  String _s(double? v) => v == null ? '–' : '${v.toStringAsFixed(3)} s';

  void _copy() {
    final stats = widget.sync.stats;
    final clock = widget.session.client.clock;
    final report = [
      '# room ${widget.code}',
      '# offset_ms ${clock.offsetMs}, best_rtt_ms ${clock.bestRttMs ?? ''}',
      '# samples ${stats.samples.length}, corrections ${stats.corrections}',
      stats.toCsv(),
    ].join('\n');
    Clipboard.setData(ClipboardData(text: report));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Sync report copied')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stats = widget.sync.stats;
    final clock = widget.session.client.clock;
    final within = stats.withinGate();
    final rows = <(String, String)>[
      ('Now', _s(stats.latest?.drift)),
      ('Median', _s(stats.percentile(0.5))),
      ('95th percentile', _s(stats.percentile(0.95))),
      ('Worst', _s(stats.percentile(1))),
      (
        'Within 0.25 s',
        within == null ? '–' : '${(within * 100).toStringAsFixed(0)}%',
      ),
      ('Corrections', '${stats.corrections}'),
      ('Samples', '${stats.samples.length}'),
      ('Clock offset', '${clock.offsetMs} ms'),
      ('Best ping', clock.bestRttMs == null ? '–' : '${clock.bestRttMs} ms'),
    ];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SyncRoom.gutterXl,
          0,
          SyncRoom.gutterXl,
          SyncRoom.gutterXl,
        ),
        child: ListView(
          shrinkWrap: true,
          children: [
            Text('Sync stats', style: theme.textTheme.titleLarge),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'How far this phone is from the room while both play. '
              'The goal is under 0.25 s.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterLg),
            for (final (label, value) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(label, style: theme.textTheme.bodyMedium),
                    ),
                    Text(value, style: SyncRoom.monoSmall(scheme.onSurface)),
                  ],
                ),
              ),
            const SizedBox(height: SyncRoom.gutterLg),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => setState(stats.clear),
                    child: const Text('Reset'),
                  ),
                ),
                const SizedBox(width: SyncRoom.gutterMd),
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.content_copy),
                    label: const Text('Copy report'),
                    onPressed: stats.samples.isEmpty ? null : _copy,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The design's voice capsule: join, mute and leave the room's voice call.
class _VoiceCapsule extends StatelessWidget {
  const _VoiceCapsule({required this.voice});
  final VoiceService voice;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: voice,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final inCall = voice.joined;
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            SyncRoom.pageMargin,
            0,
            SyncRoom.pageMargin,
            SyncRoom.gutterSm,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: SyncRoom.gutterLg,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.graphic_eq,
                  size: 18,
                  color: inCall ? scheme.secondary : scheme.outline,
                ),
                const SizedBox(width: SyncRoom.gutterSm),
                Expanded(
                  child: Text(
                    voice.error ??
                        'VOICE • ${voice.othersInVoice + (inCall ? 1 : 0)}',
                    overflow: TextOverflow.ellipsis,
                    style: voice.error == null
                        ? SyncRoom.monoSmall(scheme.onSurfaceVariant)
                        : theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                  ),
                ),
                if (inCall) ...[
                  IconButton(
                    tooltip: voice.muted ? 'Unmute' : 'Mute',
                    onPressed: voice.toggleMute,
                    icon: Icon(voice.muted ? Icons.mic_off : Icons.mic),
                  ),
                  IconButton(
                    tooltip: 'Leave voice',
                    onPressed: voice.leave,
                    icon: Icon(Icons.call_end, color: scheme.error),
                  ),
                ] else
                  TextButton.icon(
                    onPressed: voice.busy ? null : voice.join,
                    icon: const Icon(Icons.mic, size: 18),
                    label: const Text('Join voice'),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
