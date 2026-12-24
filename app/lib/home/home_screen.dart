import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../prefs/app_prefs.dart';
import '../party/room_flow.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'cinema_banner.dart';

/// Figma "Home & Cross-App Discovery": the crew row, the hero stage with
/// "Jump in" and "Start party", and the apps saved on this phone.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.userName,
    required this.isGuest,
    required this.onManageApps,
    this.onLinkGoogle,
    this.active = true,
  });
  final ApiClient api;
  final String userName;
  final bool isGuest;
  final VoidCallback onManageApps;
  final Future<void> Function()? onLinkGoogle;

  /// Whether Home is the selected tab. Leaving cancels pending room lookups.
  final bool active;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _rejoinRequest = 0;
  String? _rejoining;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.of(context)?.isCurrent == false) {
      _rejoinRequest++;
      _rejoining = null;
    }
  }

  @override
  void didUpdateWidget(HomeScreen old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api || (old.active && !widget.active)) {
      _rejoinRequest++;
      _rejoining = null;
    }
  }

  Future<void> _rejoin(
    BuildContext context,
    RecentRoom r,
    int generation,
  ) async {
    if (!mounted || PrefsScope.of(context).accountGeneration != generation) {
      return;
    }
    final route = ModalRoute.of(context);
    if (!widget.active || route?.isCurrent == false || _rejoining == r.code) {
      return;
    }
    final request = ++_rejoinRequest;
    setState(() => _rejoining = r.code);
    bool isCurrent() =>
        mounted &&
        widget.active &&
        request == _rejoinRequest &&
        route?.isCurrent != false;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final error = await RoomFlow.join(
        context,
        widget.api,
        r.code,
        isCurrent: isCurrent,
      );
      if (isCurrent() && messenger.mounted && error != null) {
        messenger.showSnackBar(SnackBar(content: Text(error)));
      }
    } finally {
      if (mounted && request == _rejoinRequest) {
        setState(() => _rejoining = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final linked = prefs.linkedApps;
    final rooms = prefs.recentRooms;
    final generation = prefs.accountGeneration;
    final titles = <String>{};
    final duplicates = {
      for (final room in rooms)
        if (!titles.add(room.title)) room.title,
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        0,
        SyncRoom.gutterLg,
        0,
        SyncRoom.gutterXl,
      ),
      children: [
        if (rooms.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: SyncRoom.pageMargin),
            child: SectionHeader('Recent rooms'),
          ),
          SizedBox(
            height: 32 + MediaQuery.textScalerOf(context).scale(40),
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: SyncRoom.pageMargin,
              ),
              children: [
                _RoomShortcut(
                  label: 'New party',
                  onTap: () => RoomFlow.create(
                    context,
                    widget.api,
                    userName: widget.userName,
                  ),
                ),
                for (final (index, r) in rooms.indexed)
                  _RoomShortcut(
                    // Number matching names in recency order without revealing codes.
                    label: duplicates.contains(r.title)
                        ? '${index + 1} · ${r.title}'
                        : r.title,
                    roomCode: r.code,
                    busy: _rejoining == r.code,
                    onTap: () => _rejoin(context, r, generation),
                  ),
              ],
            ),
          ),
          const SizedBox(height: SyncRoom.gutterXl),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SyncRoom.pageMargin),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _HeroStage(
                userName: widget.userName,
                onJumpIn: () => RoomFlow.askForCode(context, widget.api),
                onStart: () => RoomFlow.create(
                  context,
                  widget.api,
                  userName: widget.userName,
                ),
              ),
              const SizedBox(height: SyncRoom.gutterLg),
              SectionHeader(
                'Your streaming apps',
                trailing: TextButton(
                  onPressed: widget.onManageApps,
                  child: Text(
                    'Manage (${linked.length})',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: s.primary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 28 + MediaQuery.textScalerOf(context).scale(26),
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: SyncRoom.pageMargin,
            ),
            itemCount: linked.length,
            separatorBuilder: (_, _) =>
                const SizedBox(width: SyncRoom.gutterSm),
            itemBuilder: (context, i) => Material(
              color: Glass.fill(s),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
                side: const BorderSide(color: Glass.ring),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 16, 8),
                child: Row(
                  children: [
                    AppBadge(linked[i], size: 32),
                    const SizedBox(width: SyncRoom.gutterSm),
                    Text(linked[i].name, style: theme.textTheme.labelLarge),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (widget.isGuest && widget.onLinkGoogle != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              SyncRoom.pageMargin,
              SyncRoom.section,
              SyncRoom.pageMargin,
              0,
            ),
            child: GlassCard(
              padding: const EdgeInsets.all(SyncRoom.gutterLg),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Keep your account',
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          'You’re a guest. Link Google to keep your name '
                          'and rooms.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: s.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: SyncRoom.gutterMd),
                  GlassPillButton(
                    dense: true,
                    label: 'Link Google',
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      try {
                        await widget.onLinkGoogle!();
                      } catch (e) {
                        final message = accountFeedback(e);
                        if (context.mounted &&
                            messenger.mounted &&
                            message != null) {
                          messenger.showSnackBar(
                            SnackBar(content: Text(message)),
                          );
                        }
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Keep the complete room name available via long press and screen reader.
class _RoomShortcut extends StatelessWidget {
  const _RoomShortcut({
    required this.label,
    required this.onTap,
    this.roomCode,
    this.busy = false,
  });
  final String label;
  final VoidCallback onTap;
  final String? roomCode;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final code = roomCode;
    final tones = [s.primary, s.tertiary, s.secondary];
    final accent = code == null
        ? s.primary
        : tones[code.hashCode % tones.length];
    final radius = BorderRadius.circular(SyncRoom.radiusXl);
    return Padding(
      padding: const EdgeInsets.only(right: SyncRoom.gutterSm),
      child: Semantics(
        button: true,
        enabled: !busy,
        liveRegion: busy,
        label: busy ? 'Joining $label' : label,
        onTap: busy ? null : onTap,
        excludeSemantics: true,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: Material(
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(
                color: code == null
                    ? s.primary.withValues(alpha: 0.32)
                    : Glass.ring,
              ),
            ),
            color: code == null
                ? s.primary.withValues(alpha: 0.08)
                : s.surfaceContainer,
            child: InkWell(
              onTap: busy ? null : onTap,
              borderRadius: radius,
              child: SizedBox(
                width:
                    (code == null ? 112 : 136) +
                    MediaQuery.textScalerOf(context).scale(12),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      if (busy)
                        SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: accent,
                          ),
                        )
                      else
                        Icon(
                          code == null ? Icons.add : Icons.movie_outlined,
                          color: accent,
                          size: 20,
                        ),
                      const SizedBox(width: SyncRoom.gutterSm),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: code == null ? s.primary : s.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The full-bleed cinema stage card with the two pill CTAs.
class _HeroStage extends StatelessWidget {
  const _HeroStage({
    required this.userName,
    required this.onJumpIn,
    required this.onStart,
  });
  final String userName;
  final VoidCallback onJumpIn;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final first = userName.trim().split(' ').first;
    final stacked =
        MediaQuery.sizeOf(context).width <
        24 * MediaQuery.textScalerOf(context).scale(14);
    return Material(
      color: s.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SyncRoom.radius2xl),
        side: const BorderSide(color: Glass.ringBright),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const CinemaBanner(),
          Padding(
            padding: const EdgeInsets.all(SyncRoom.gutterLg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  first.isEmpty
                      ? 'Watch together'
                      : 'Hi $first, ready to watch?',
                  style: theme.textTheme.headlineMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'Join with a code or start a room to watch in sync with friends.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: s.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: SyncRoom.gutterLg),
                Flex(
                  direction: stacked ? Axis.vertical : Axis.horizontal,
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.stretch
                      : CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      fit: stacked ? FlexFit.loose : FlexFit.tight,
                      child: PrimaryPill(
                        label: 'Jump in',
                        icon: Icons.play_arrow,
                        onPressed: onJumpIn,
                      ),
                    ),
                    const SizedBox(
                      width: SyncRoom.gutterSm,
                      height: SyncRoom.gutterSm,
                    ),
                    Flexible(
                      fit: stacked ? FlexFit.loose : FlexFit.tight,
                      child: GlassPillButton(
                        label: 'Start party',
                        icon: Icons.add,
                        onPressed: onStart,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
