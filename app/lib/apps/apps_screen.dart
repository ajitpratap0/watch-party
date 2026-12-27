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
        const SectionHeader('Your streaming apps', large: true),
        Text(
          'YouTube plays here. For other services, use the shared countdown and press Play in your own app.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: s.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: SyncRoom.section),
        const SectionHeader('Saved on this phone'),
        for (final app in linked)
          _AppRow(
            app: app,
            subtitle: app.playsInApp
                ? 'Ready • plays inside SyncRoom'
                : 'Saved • play in your own app',
            trailing: app.playsInApp
                ? Icon(Icons.check_circle, color: s.secondary, size: 20)
                : IconButton(
                    tooltip: 'Remove ${app.name} from saved apps',
                    icon: Icon(Icons.bookmark_rounded, color: s.primary),
                    onPressed: () => prefs.setLinked(app, false),
                  ),
          ),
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
            _AppRow(
              app: app,
              subtitle: 'Watch in your app',
              trailing: IconButton(
                tooltip: 'Save ${app.name} on this phone',
                icon: Icon(
                  Icons.bookmark_add_outlined,
                  color: s.onSurfaceVariant,
                ),
                onPressed: () => prefs.setLinked(app, true),
              ),
            ),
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
  const _AppRow({
    required this.app,
    required this.subtitle,
    required this.trailing,
  });
  final StreamingApp app;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final stacked = MediaQuery.textScalerOf(context).scale(14) > 21;
    return Padding(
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
          trailing,
        ],
      ),
    );
  }
}
