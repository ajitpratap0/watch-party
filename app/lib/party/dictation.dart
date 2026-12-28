import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, kDebugMode;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../voice/voice_service.dart';
import 'local_job.dart';
import 'party_session.dart';
import 'sync_health.dart';

const dictationEnabled = kDebugMode && bool.fromEnvironment('WP_DICTATION');

/// Final text only. This button has no send callback and never replaces a
/// selection, edits made during recognition or an active composing range.
class DictationButton extends StatefulWidget {
  const DictationButton({
    super.key,
    required this.session,
    required this.health,
    required this.input,
  });

  final PartySession session;
  final ValueListenable<SyncHealth> health;
  final TextEditingController input;

  @override
  State<DictationButton> createState() => _DictationButtonState();
}

class _DictationButtonState extends State<DictationButton>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('syncroom/dictation');
  static int _next = 0;
  DictationLease? _lease;
  Object? _revision;

  bool get _ready {
    final phase = widget.health.value.phase;
    return widget.session.ready &&
        widget.session.chatOn &&
        phase != SyncPhase.syncing &&
        phase != SyncPhase.stuck &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true &&
        PrefsScope.of(context).roomsAllowed;
  }

  Object get _current => (
    widget.session,
    widget.session.me?.id,
    widget.session.state.mediaId,
    widget.session.state.mediaTitle,
    widget.input.text,
    PrefsScope.of(context).accountGeneration,
    Localizations.localeOf(context),
    WidgetsBinding.instance.platformDispatcher.locale,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listen(widget);
  }

  void _listen(DictationButton button) {
    button.session.addListener(_check);
    button.health.addListener(_check);
    button.input.addListener(_check);
  }

  void _detach(DictationButton button) {
    button.session.removeListener(_check);
    button.health.removeListener(_check);
    button.input.removeListener(_check);
    _cancel();
  }

  @override
  void didUpdateWidget(DictationButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.session != oldWidget.session ||
        widget.health != oldWidget.health ||
        widget.input != oldWidget.input) {
      _detach(oldWidget);
      _listen(widget);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _check();
  }

  @override
  void didChangeLocales(List<Locale>? locales) => _cancel();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancel();
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detach(widget);
    super.dispose();
  }

  void _check() {
    if (_lease != null && (!_ready || _revision != _current)) _cancel();
  }

  void _cancel() {
    unawaited(_lease?.cancel());
  }

  void _notice(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _retry(DictationLease lease) async {
    final released = await lease.cancel();
    if (!mounted) return;
    setState(() {});
    if (!released && _ready) {
      _notice('Microphone still busy. Stop other recordings and retry.');
    }
  }

  Future<void> _start() async {
    if (!dictationEnabled || !_ready || _lease != null) return;
    final pending = CloudflareVoice.pendingDictationRelease;
    if (pending != null) return _retry(pending);
    final job = Object();
    if (!LocalJob.tryAcquire(job)) {
      _notice('Another task is running. Try again later.');
      return;
    }
    final id = (++_next).toString();
    final lease = widget.session.voice?.reserveDictation(() async {
      final stopped = await _channel
          .invokeMethod<bool>('cancel', {'id': id})
          .timeout(const Duration(seconds: 4));
      if (stopped == true) LocalJob.release(job);
      return stopped == true;
    });
    if (lease == null) {
      LocalJob.release(job);
      _notice('Leave voice before dictating a draft.');
      return;
    }
    _revision = _current;
    setState(() => _lease = lease);
    String? result;
    try {
      result = await _channel
          .invokeMethod<String>('start', {
            'id': id,
            'locale': WidgetsBinding.instance.platformDispatcher.locale
                .toLanguageTag(),
          })
          .timeout(const Duration(seconds: 35));
    } on MissingPluginException {
      // A build without the adapter never acquired capture.
    } catch (_) {
      // Never surface a provider error or free the mic on a timeout alone.
      await lease.cancel();
    }
    if (!lease.cancelled) {
      lease.finish();
      LocalJob.release(job);
    }
    if (!mounted || _lease != lease) return;
    final current = !lease.cancelled && _ready && _revision == _current;
    _revision = null;
    setState(() => _lease = null);
    if (!current) return;
    final words = result?.trim();
    if (words == null || words.isEmpty) {
      _notice(
        'Dictation unavailable. Check microphone access and offline languages, or type instead.',
      );
      return;
    }
    final value = widget.input.value;
    if (!value.composing.isCollapsed) return;
    final space = value.text.trimRight() == value.text && value.text.isNotEmpty;
    final draft = '${value.text}${space ? ' ' : ''}$words';
    if (draft.length > maxChatLength) {
      _notice('Draft unchanged. Keep messages to $maxChatLength characters.');
      return;
    }
    widget.input.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = _lease != null;
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.session.voice?.status,
        widget.health,
      ]),
      builder: (context, _) {
        final pending = CloudflareVoice.pendingDictationRelease;
        if (!active && pending != null) {
          return IconButton(
            tooltip: 'Retry microphone release',
            onPressed: () => _retry(pending),
            icon: const Icon(Icons.refresh),
          );
        }
        if (!active && widget.session.voice?.status.value != VoiceStatus.off) {
          return const SizedBox.shrink();
        }
        return Semantics(
          liveRegion: active,
          label: active ? 'Dictating draft' : null,
          child: IconButton(
            tooltip: active ? 'Cancel dictation' : 'Dictate draft',
            icon: active
                ? Icon(
                    Icons.stop_circle,
                    color: Theme.of(context).colorScheme.error,
                  )
                : const Icon(Icons.keyboard_voice_outlined),
            onPressed: active
                ? _cancel
                : _ready
                ? _start
                : null,
          ),
        );
      },
    );
  }
}
