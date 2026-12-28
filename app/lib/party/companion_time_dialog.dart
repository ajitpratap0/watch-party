import 'package:material_ui/material_ui.dart';

import '../theme/syncroom.dart';
import 'companion_time.dart';

/// Pushed above the room so that the keyboard can hide its media panel.
class CompanionTimeDialog extends StatefulWidget {
  const CompanionTimeDialog({super.key, required this.onConfirm});

  final ValueChanged<int> onConfirm;

  @override
  State<CompanionTimeDialog> createState() => _CompanionTimeDialogState();
}

class _CompanionTimeDialogState extends State<CompanionTimeDialog> {
  String _input = '';

  @override
  Widget build(BuildContext context) {
    final seconds = parseCompanionTime(_input);
    final invalid = _input.isNotEmpty && seconds == null;
    final theme = Theme.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Edit manual time', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text(
              'Enter elapsed time as 4218, 42:18 or 1:02:03. Only you see this until you share it.',
            ),
            const SizedBox(height: 16),
            TextField(
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              enableSuggestions: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Elapsed time'),
              onChanged: (text) => setState(() => _input = text),
            ),
            const SizedBox(height: 8),
            Semantics(
              container: true,
              liveRegion: true,
              child: Text(
                seconds != null
                    ? 'Preview ${formatClock(seconds.toDouble())}'
                    : invalid
                    ? 'Use minutes and seconds from 00 to 59. Maximum 48:00:00.'
                    : 'Maximum 48:00:00',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: invalid
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () {
                    if (context.mounted &&
                        ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).pop();
                    }
                  },
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: seconds == null
                      ? null
                      : () {
                          if (mounted &&
                              seconds == parseCompanionTime(_input)) {
                            widget.onConfirm(seconds);
                          }
                        },
                  child: const Text('Use time'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
