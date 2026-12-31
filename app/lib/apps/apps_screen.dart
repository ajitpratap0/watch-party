import 'package:material_ui/material_ui.dart';

import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'app_region.dart';
import 'streaming_apps.dart';

/// Streaming apps saved as preferences on this phone.
///
/// Viewers control playback in their own apps during the shared countdown.
class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key});

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends State<AppsScreen> {
  // A row keeps its keyboard focus when saving moves it to the other list.
  final _rows = {for (final app in StreamingApp.all) app: GlobalKey()};

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final linked = prefs.linkedApps;
    final region = prefs.region;
    final unsaved = region.allApps.where((a) => !prefs.isLinked(a));
    final available = unsaved.where(region.apps.contains).toList();
    final elsewhere = unsaved.where((a) => !region.apps.contains(a)).toList();
    final note = theme.textTheme.bodyMedium?.copyWith(
      color: s.onSurfaceVariant,
    );
    final saved = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader('Saved on this phone'),
        GroupCard(
          children: [
            for (final app in linked)
              _AppRow(key: _rows[app], app: app, saved: true),
          ],
        ),
      ],
    );
    final more = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupCard(
          children: [
            ListRow(
              leading: const IconTile(Icons.public_rounded),
              title: 'Show apps for',
              subtitle: region.label,
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: s.onSurfaceVariant,
              ),
              onTap: () => showAppRegionSheet(context),
            ),
          ],
        ),
        const SizedBox(height: SyncRoom.section),
        for (final (title, apps) in [
          ('More apps to save', available),
          ('Popular in other countries', elsewhere),
        ])
          if (apps.isNotEmpty) ...[
            SectionHeader(title),
            GroupCard(
              children: [
                for (final app in apps)
                  _AppRow(key: _rows[app], app: app, saved: false),
              ],
            ),
            if (apps == available && elsewhere.isNotEmpty)
              const SizedBox(height: SyncRoom.section),
          ],
        const SizedBox(height: SyncRoom.gutterMd),
        Text(
          'Save a shortcut on this phone without connecting a streaming account. Each person needs their own subscription where required.',
          style: note?.copyWith(fontSize: 13, height: 1.4),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide = Layout.twoPane(box.maxWidth, context);
        final margin = Layout.rail(context)
            ? SyncRoom.gutterXl
            : SyncRoom.pageMargin;
        return ListView(
          padding: EdgeInsets.fromLTRB(margin, 4, margin, SyncRoom.gutterXl),
          children: [
            Text(
              'YouTube plays here. For other services, use the shared countdown and press Play in your own app.',
              style: note,
            ),
            const SizedBox(height: SyncRoom.section),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: saved),
                  const SizedBox(width: SyncRoom.gutterXl),
                  Expanded(child: more),
                ],
              )
            else ...[
              saved,
              const SizedBox(height: SyncRoom.section),
              more,
            ],
            const SizedBox(height: SyncRoom.gutterLg),
            Text(
              'Yapcorn never asks for your streaming passwords.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: s.onSurfaceVariant,
              ),
            ),
          ],
        );
      },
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
        ? 'Plays inside Yapcorn'
        : saved
        ? 'Play in your own app'
        : 'Save a shortcut';
    final action = saved
        ? 'Remove ${app.name} from saved apps'
        : 'Save ${app.name} on this phone';
    final row = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 6, 10),
      child: Row(
        children: [
          if (!stacked) ...[AppBadge(app), const SizedBox(width: 14)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.name, style: theme.textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: s.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: SyncRoom.gutterSm),
          SizedBox.square(
            dimension: 48,
            child: app.playsInApp
                ? Icon(Icons.check_circle_rounded, color: s.secondary, size: 22)
                : Icon(
                    saved
                        ? Icons.bookmark_rounded
                        : Icons.bookmark_add_outlined,
                    size: 22,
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
        child: InkWell(onTap: toggle, child: row),
      ),
    );
  }
}

/// Picks the country whose apps are listed first.
Future<void> showAppRegionSheet(BuildContext context) {
  final prefs = PrefsScope.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => SheetBody(
      children: [
        const SheetHeader(
          'Show apps for',
          note: 'Apps used there are listed first. You can still pick any app.',
        ),
        const SizedBox(height: 16),
        GroupCard(
          indent: 16,
          children: [
            for (final region in AppRegion.values)
              MergeSemantics(
                child: Semantics(
                  selected: region == prefs.region,
                  child: ListRow(
                    title: region.label,
                    trailing: region == prefs.region
                        ? Icon(
                            Icons.check_rounded,
                            color: Theme.of(context).colorScheme.primary,
                          )
                        : null,
                    onTap: () {
                      prefs.setRegion(region);
                      Navigator.of(context).pop();
                    },
                  ),
                ),
              ),
          ],
        ),
      ],
    ),
  );
}
