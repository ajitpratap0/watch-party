import 'package:material_ui/material_ui.dart';

import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'streaming_apps.dart';

/// Streaming apps saved as preferences on this phone.
///
/// Viewers control playback in their own apps during the shared countdown.
class AppsScreen extends StatelessWidget {
  const AppsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final linked = StreamingApp.all.where(prefs.isLinked).toList();
    final available = StreamingApp.all
        .where((a) => !prefs.isLinked(a))
        .toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        SyncRoom.gutterLg,
        SyncRoom.pageMargin,
        SyncRoom.gutterXl,
      ),
      children: [
        SectionHeader(
          'Your streaming apps',
          large: MediaQuery.textScalerOf(context).scale(14) <= 21,
        ),
        Text(
          'YouTube plays here. For other services, use the shared countdown and press Play in your own app.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: s.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: SyncRoom.section),
        const SectionHeader('Saved on this phone'),
        for (final app in linked)
          _AppRow(key: ValueKey(app.id), app: app, saved: true),
        if (available.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.section),
          const SectionHeader('More apps to save'),
          Text(
            'Save a shortcut on this phone without connecting a streaming account. Each person needs their own subscription where required.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: s.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: SyncRoom.gutterMd),
          for (final app in available)
            _AppRow(key: ValueKey(app.id), app: app, saved: false),
        ],
        const SizedBox(height: SyncRoom.gutterLg),
        Text(
          'SyncRoom never asks for your streaming passwords.',
          style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({super.key, required this.app, required this.saved});
  final StreamingApp app;
  final bool saved;

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final stacked = MediaQuery.textScalerOf(context).scale(14) > 21;
    final subtitle = app.playsInApp
        ? 'Ready • plays inside SyncRoom'
        : saved
        ? 'Saved • play in your own app'
        : 'Watch in your app';
    final action = saved
        ? 'Remove ${app.name} from saved apps'
        : 'Save ${app.name} on this phone';
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          if (!stacked) ...[
            AppBadge(app),
            const SizedBox(width: SyncRoom.gutterLg),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.name, style: theme.textTheme.titleMedium),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: app.playsInApp ? s.secondary : s.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: SyncRoom.gutterSm),
          SizedBox.square(
            dimension: 48,
            child: app.playsInApp
                ? Icon(Icons.check_circle, color: s.secondary, size: 20)
                : Icon(
                    saved
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_add_outlined,
                    color: saved ? s.primary : s.onSurfaceVariant,
                  ),
          ),
        ],
      ),
    );

    if (app.playsInApp) return row;
    void toggle() => prefs.setLinked(app, !saved);
    return Semantics(
      container: true,
      label: app.name,
      hint: action,
      button: true,
      toggled: saved,
      onTap: toggle,
      excludeSemantics: true,
      child: Tooltip(
        message: action,
        child: InkWell(
          borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
          onTap: toggle,
          child: row,
        ),
      ),
    );
  }
}
