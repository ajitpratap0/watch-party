import 'package:material_ui/material_ui.dart';

import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// The parent supplies the saved choices, including any changes made elsewhere.
class TelemetrySettings extends StatefulWidget {
  const TelemetrySettings({
    super.key,
    required this.analytics,
    required this.diagnostics,
    required this.onChanged,
  });

  final bool analytics;

  /// Null when this build has nowhere to send reports. The switch is left out.
  final bool? diagnostics;
  final Future<bool> Function({
    required bool analytics,
    required bool diagnostics,
  })
  onChanged;

  @override
  State<TelemetrySettings> createState() => _TelemetrySettingsState();
}

enum _Choice { analytics, diagnostics }

class _TelemetrySettingsState extends State<TelemetrySettings> {
  _Choice? _saving;
  _Choice? _failed;

  Future<void> _change(_Choice choice, bool value) async {
    if (!mounted || _saving != null) return;
    setState(() {
      _saving = choice;
      _failed = null;
    });
    bool saved;
    try {
      saved = await widget.onChanged(
        analytics: choice == _Choice.analytics ? value : widget.analytics,
        diagnostics: choice == _Choice.diagnostics
            ? value
            : widget.diagnostics ?? false,
      );
    } catch (_) {
      saved = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = null;
      _failed = saved ? null : choice;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detail = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget toggle(
      _Choice choice,
      String title,
      String description,
      bool value,
    ) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: theme.textTheme.titleMedium),
          subtitle: Text(description, style: detail),
          value: value,
          onChanged: _saving == null ? (next) => _change(choice, next) : null,
        ),
        if (_saving == choice || _failed == choice)
          Semantics(
            liveRegion: true,
            child: _saving == choice
                ? const Text('Saving choice…')
                : Text(
                    'Couldn’t save this choice. Try again.',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader('Optional sharing'),
        GlassCard(
          padding: const EdgeInsets.symmetric(
            horizontal: SyncRoom.gutterLg,
            vertical: 14,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.diagnostics == null
                    ? 'This is off by default and applies to everyone on this device. '
                          'Usage analytics go to Google Firebase with a random installation number.'
                    : 'Both options are off by default and apply to everyone on this device. '
                          'Usage analytics go to Google Firebase and diagnostics to Sentry, each with a random installation number.',
                style: detail,
              ),
              const SizedBox(height: SyncRoom.gutterSm),
              toggle(
                _Choice.analytics,
                'Usage analytics',
                'Share app interactions to help us understand which features people use.',
                widget.analytics,
              ),
              if (widget.diagnostics case final diagnostics?)
                toggle(
                  _Choice.diagnostics,
                  'Diagnostics',
                  'Share what kind of crash happened, where in the code, your phone model and how long room requests take. Never chat, names or room codes.',
                  diagnostics,
                ),
              const SizedBox(height: SyncRoom.gutterSm),
              Text(
                'You can change these choices anytime. Turning them off won’t erase reports already sent.',
                style: detail,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
