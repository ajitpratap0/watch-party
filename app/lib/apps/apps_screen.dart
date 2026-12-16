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
        120,
      ),
      children: [
        SectionHeader(
          'Your streaming apps',
          large: true,
          trailing: StatusPill(
            '${linked.length} / ${StreamingApp.all.length} SAVED',
            tone: PillTone.mint,
          ),
        ),
        Text(
          'Save the apps you use on this phone. YouTube plays inside SyncRoom. '
          'For other services, use the shared countdown and control playback '
          'in your own app.',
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
            linked: true,
            trailing: app.playsInApp
                ? Icon(Icons.check_circle, color: s.secondary, size: 20)
                : PopupMenuButton<void>(
                    tooltip: 'Options',
                    icon: Icon(
                      Icons.check_circle,
                      color: s.secondary,
                      size: 20,
                    ),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        onTap: () => prefs.setLinked(app, false),
                        child: const Text('Remove'),
                      ),
                    ],
                  ),
          ),
        if (available.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.section),
          const SectionHeader('More apps to save'),
          for (final app in available)
            _AppRow(
              app: app,
              subtitle: app.blurb,
              linked: false,
              trailing: GlassPillButton(
                label: 'Save',
                onPressed: () => prefs.setLinked(app, true),
              ),
            ),
        ],
        const SizedBox(height: SyncRoom.gutterLg),
        Text(
          'Saving an app does not connect an account. Each person needs their '
          'own subscription where required. SyncRoom never asks for '
          'your streaming passwords.',
          style: theme.textTheme.bodySmall?.copyWith(color: s.outline),
        ),
      ],
    );
  }
}

class _AppRow extends StatelessWidget {
  const _AppRow({
    required this.app,
    required this.subtitle,
    required this.linked,
    required this.trailing,
  });
  final StreamingApp app;
  final String subtitle;
  final bool linked;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: SyncRoom.gutterSm),
      child: GlassCard(
        child: Row(
          children: [
            AppBadge(app),
            const SizedBox(width: SyncRoom.gutterMd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(app.name, style: theme.textTheme.titleMedium),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: linked ? s.secondary : s.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SyncRoom.gutterSm),
            trailing,
          ],
        ),
      ),
    );
  }
}
