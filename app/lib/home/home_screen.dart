import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../prefs/app_prefs.dart';
import '../party/room_flow.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Figma "Home & Cross-App Discovery": the crew row, the hero stage with
/// "Jump in" and "Start party", and the apps saved on this phone.
class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.userName,
    required this.isGuest,
    required this.onManageApps,
    this.onLinkGoogle,
  });
  final ApiClient api;
  final String userName;
  final bool isGuest;
  final VoidCallback onManageApps;
  final Future<void> Function()? onLinkGoogle;

  Future<void> _rejoin(BuildContext context, RecentRoom r) async {
    final messenger = ScaffoldMessenger.of(context);
    final error = await RoomFlow.join(context, api, r.code);
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final linked = prefs.linkedApps;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        0,
        SyncRoom.gutterLg,
        0,
        120, // clear the floating nav dock
      ),
      children: [
        // Crew row: start a party, or hop back into a recent room.
        SizedBox(
          height: 76 + MediaQuery.textScalerOf(context).scale(16),
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(
              horizontal: SyncRoom.pageMargin,
            ),
            children: [
              _Bubble(
                label: 'New party',
                onTap: () => RoomFlow.create(context, api, userName: userName),
                child: Icon(Icons.add, color: s.onSurface),
              ),
              for (final r in prefs.recentRooms)
                _Bubble(
                  label: r.title,
                  ring: s.secondary,
                  onTap: () => _rejoin(context, r),
                  child: Text(
                    r.title.trim().isEmpty
                        ? '?'
                        : r.title.trim().characters.first.toUpperCase(),
                    style: theme.textTheme.titleLarge,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: SyncRoom.gutterXl),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: SyncRoom.pageMargin),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SectionHeader(
                'Watch together',
                large: true,
                trailing: MonoLabel(
                  prefs.recentRooms.isEmpty
                      ? 'IN SYNC'
                      : '${prefs.recentRooms.length} RECENT',
                ),
              ),
              _HeroStage(
                userName: userName,
                onJumpIn: () => RoomFlow.askForCode(context, api),
                onStart: () =>
                    RoomFlow.create(context, api, userName: userName),
              ),
              const SizedBox(height: SyncRoom.section),
              SectionHeader(
                'Your streaming apps',
                trailing: InkWell(
                  onTap: onManageApps,
                  borderRadius: Glass.pill,
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Text(
                      'Manage (${linked.length})',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: s.primary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 52,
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
              shape: const StadiumBorder(side: BorderSide(color: Glass.ring)),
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
        if (isGuest && onLinkGoogle != null)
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
                        await onLinkGoogle!();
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

/// A round story bubble with a label under it.
class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.label,
    required this.child,
    required this.onTap,
    this.ring,
  });
  final String label;
  final Widget child;
  final VoidCallback onTap;
  final Color? ring;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: SyncRoom.gutterMd),
      child: Semantics(
        button: true,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: SizedBox(
            width: 64,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
              child: Column(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: s.surfaceContainerHigh.withValues(alpha: 0.7),
                      border: Border.all(
                        color: ring ?? Glass.ringBright,
                        width: ring == null ? 1 : 2,
                      ),
                    ),
                    child: child,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: s.onSurfaceVariant,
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
    return Container(
      constraints: const BoxConstraints(minHeight: 300),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(SyncRoom.radius3xl),
        border: Border.all(color: Glass.ringBright),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              s.primaryContainer.withValues(alpha: 0.3),
              s.surfaceContainerLowest,
            ),
            s.surfaceContainerLowest,
            s.surfaceContainerLowest,
          ],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 50,
            offset: Offset(0, 25),
            spreadRadius: -12,
          ),
        ],
      ),
      padding: const EdgeInsets.all(SyncRoom.gutterLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Wrap(
            spacing: SyncRoom.gutterSm,
            runSpacing: SyncRoom.gutterSm,
            children: [
              StatusPill('YOUTUBE'),
              StatusPill('VOICE', tone: PillTone.mint, icon: Icons.mic),
            ],
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: SyncRoom.gutterLg),
              Text(
                first.isEmpty
                    ? 'Your crew, in sync'
                    : 'Hi $first, ready to watch?',
                style: theme.textTheme.headlineMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Start a room, share the code, and everyone plays in sync.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SyncRoom.gutterLg),
              Flex(
                direction: stacked ? Axis.vertical : Axis.horizontal,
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
                      icon: Icons.add_circle_outline,
                      onPressed: onStart,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
