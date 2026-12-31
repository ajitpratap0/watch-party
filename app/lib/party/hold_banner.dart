import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../theme/syncroom.dart';
import 'party_session.dart';

/// Says who the paused room is waiting for. The phone can tell that a video
/// has stopped, but not for certain that an ad is the reason.
class HoldBanner extends StatelessWidget {
  const HoldBanner({super.key, required this.session});
  final PartySession session;

  @override
  Widget build(BuildContext context) {
    final waiting = session.heldFor;
    if (waiting.isEmpty) return const SizedBox.shrink();
    final others = [
      for (final m in session.members)
        if (m.id != session.me?.id && waiting.contains(m.id)) m.name,
    ];
    final text = switch (others) {
      [] => context.text.holdEveryoneIsWaitingForYour,
      [final name] => context.text.holdWaitingForNameSAd(name),
      _ => context.text.holdWaitingForCountPeoplesAds(others.length),
    };
    return NoticeStrip(
      icon: Icons.hourglass_top_rounded,
      text: text,
      action: session.isHost && others.isNotEmpty
          ? TextButton(
              onPressed: () => session.play(session.state.position),
              child: Text(context.text.holdDontWait),
            )
          : null,
    );
  }
}

/// A full-width note under the player when playback needs an explanation.
class NoticeStrip extends StatelessWidget {
  const NoticeStrip({
    super.key,
    required this.icon,
    required this.text,
    this.color,
    this.action,
  });
  final IconData icon;
  final String text;

  /// Butter unless given: something is off, and nothing is broken.
  final Color? color;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final tone = color ?? s.tertiary;
    final note = Row(
      children: [
        Icon(icon, size: 20, color: tone),
        const SizedBox(width: 10),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: theme.textTheme.titleSmall?.copyWith(color: tone),
            ),
          ),
        ),
      ],
    );
    final action = this.action;
    return Container(
      color: Color.alphaBlend(tone.withValues(alpha: .11), SyncRoom.bar(s)),
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsetsDirectional.fromSTEB(20, 6, 12, 6),
      alignment: AlignmentDirectional.centerStart,
      child: action == null
          ? note
          : MediaQuery.textScalerOf(context).scale(14) > 20
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [note, const SizedBox(height: 4), action],
            )
          : Row(
              children: [
                Expanded(child: note),
                const SizedBox(width: 8),
                action,
              ],
            ),
    );
  }
}
