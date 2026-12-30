import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Report [person], or one [message] of theirs. Pops true once it is sent.
class ReportSheet extends StatefulWidget {
  const ReportSheet({
    super.key,
    required this.api,
    required this.person,
    this.roomCode,
    this.message,
  });
  final ApiClient api;
  final Member person;
  final String? roomCode;
  final String? message;

  /// Server REPORT_REASONS, in the order people see them.
  static const reasons = {
    'harassment': 'Harassment or bullying',
    'hate': 'Hate speech',
    'sexual': 'Sexual content',
    'child_safety': 'A child may be at risk',
    'violence': 'Violence or threats',
    'spam': 'Spam or scam',
    'other': 'Something else',
  };

  @override
  State<ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<ReportSheet> {
  static const _maxDetails = 1000;
  final _details = TextEditingController();
  String? _reason;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    final reason = _reason;
    if (reason == null) {
      setState(() => _error = 'Choose a reason first');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.report(
        widget.person.id,
        reason: reason,
        details: _details.text.trim(),
        roomCode: widget.roomCode,
        message: widget.message,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (e) {
          ApiException(status: 429) =>
            'You’ve sent a lot of reports today. Try again tomorrow.',
          ApiException(status: 404) => 'That account no longer exists.',
          _ => 'Couldn’t send the report. Check your connection and try again.',
        };
      });
      return;
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: s.onSurfaceVariant,
    );
    return SheetBody(
      children: [
        SheetHeader(
          widget.message == null
              ? 'Report ${widget.person.name}'
              : 'Report message from ${widget.person.name}',
          note: widget.message == null
              ? 'The Yapcorn team sees this report. ${widget.person.name} isn’t told.'
              : 'The Yapcorn team sees this report and the message. ${widget.person.name} isn’t told.',
        ),
        if (widget.message case final message?) ...[
          const SizedBox(height: SyncRoom.gutterLg),
          GlassCard(
            padding: const EdgeInsets.all(16),
            child: Text(message, maxLines: 4, overflow: TextOverflow.ellipsis),
          ),
        ],
        const SizedBox(height: SyncRoom.gutterMd),
        RadioGroup<String>(
          groupValue: _reason,
          onChanged: (value) => setState(() {
            _reason = value;
            _error = null;
          }),
          child: GroupCard(
            indent: 16,
            children: [
              for (final MapEntry(:key, :value) in ReportSheet.reasons.entries)
                RadioListTile<String>(
                  contentPadding: const EdgeInsetsDirectional.only(
                    start: 16,
                    end: 8,
                  ),
                  controlAffinity: ListTileControlAffinity.trailing,
                  value: key,
                  enabled: !_busy,
                  title: Text(value, style: theme.textTheme.titleMedium),
                ),
            ],
          ),
        ),
        if (_reason == 'child_safety')
          Text(
            'If someone is in danger now, contact your local police too.',
            style: muted,
          ),
        const SizedBox(height: SyncRoom.gutterLg),
        const FieldLabel('What happened? (optional)'),
        TextField(
          controller: _details,
          enabled: !_busy,
          minLines: 2,
          maxLines: 4,
          maxLength: _maxDetails,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Anything that helps us understand',
          ),
        ),
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: HelperText(_error!, color: s.error),
          ),
        const SizedBox(height: SyncRoom.gutterMd),
        PrimaryPill(
          label: 'Send report',
          icon: Icons.flag_outlined,
          busy: _busy,
          onPressed: _send,
        ),
      ],
    );
  }
}
