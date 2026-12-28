import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'local_job.dart';

const translationEnabled = kDebugMode && bool.fromEnvironment('WP_TRANSLATION');

enum TranslationStatus {
  available,
  missing,
  unsupported,
  busy,
  failed,
  cancelled,
  stale,
  ok,
  removed,
}

enum TranslationAction { check, download, remove, translate, cancel }

// These are candidates for the opt-in debug experiment only. Withdrawing
// a direction from a provider must not implicitly disable its reverse.
enum TranslationDirection {
  englishToHindi('en', 'hi', 'English', 'Hindi'),
  hindiToEnglish('hi', 'en', 'Hindi', 'English');

  const TranslationDirection(this.source, this.target, this.from, this.to);
  final String source, target, from, to;
  String get label => '$from → $to';

  static List<TranslationDirection> get candidates =>
      switch (defaultTargetPlatform) {
        TargetPlatform.android => const [englishToHindi, hindiToEnglish],
        TargetPlatform.iOS => const [englishToHindi, hindiToEnglish],
        _ => const [],
      };
}

class TranslationRequest {
  const TranslationRequest(this.action, this.direction, [this.text]);
  final TranslationAction action;
  final TranslationDirection direction;
  final String? text;
}

class TranslationReply {
  const TranslationReply(this.status, [this.text]);
  final TranslationStatus status;
  final String? text;
}

abstract interface class TranslationEngine {
  Future<TranslationReply> run(TranslationRequest request);
}

class NativeTranslation implements TranslationEngine {
  const NativeTranslation();
  static const channel = MethodChannel('app.watchparty/translation');
  @override
  Future<TranslationReply> run(TranslationRequest request) async {
    if (!TranslationDirection.candidates.contains(request.direction)) {
      return const TranslationReply(TranslationStatus.unsupported);
    }
    try {
      final map = await channel.invokeMapMethod<String, dynamic>(
        request.action.name,
        {
          'source': request.direction.source,
          'target': request.direction.target,
          if (request.action == TranslationAction.translate)
            'text': request.text,
        },
      );
      final status = TranslationStatus.values.byName(map!['status']);
      final String? text = map['text'];
      if (status == TranslationStatus.ok &&
          (request.action != TranslationAction.translate || text == null)) {
        return const TranslationReply(TranslationStatus.failed);
      }
      return TranslationReply(status, text);
    } on MissingPluginException {
      return const TranslationReply(TranslationStatus.unsupported);
    } catch (_) {
      return const TranslationReply(TranslationStatus.failed);
    }
  }
}

class ProtectedMessage {
  ProtectedMessage._(this.masked, this.tokens);
  final String masked;
  final List<String> tokens;
  // Match entire spans before individual numbers. A keycap starts with a
  // digit and a URL may include times, ports or other protected content.
  static const _links =
      r'(?:[a-z][\w+.-]*://|www\.)\S+|(?:[\w-]+\.)+[a-z]{2,}(?::[0-9]+)?(?:[/?#]\S*)?';
  static const _flagsAndKeycaps =
      r'[#*0-9]\uFE0F?\u20E3|\p{Regional_Indicator}{1,2}';
  static const _emoji =
      r'\p{Extended_Pictographic}(?:[\uFE0F\p{Emoji_Modifier}\u{E0020}-\u{E007F}]|\u200D\p{Extended_Pictographic})*';
  static const _numbersAndTimes =
      r'[+-]?\p{N}+(?:[.:,/-]\p{N}+)*(?:%|[ \t\u00A0\u202F]*[ap]m\b)?';
  static final _protected = RegExp(
    const [_links, _flagsAndKeycaps, _emoji, _numbersAndTimes].join('|'),
    unicode: true,
    caseSensitive: false,
  );
  static final _unsafe = RegExp(r'[⟦⟧\u202a-\u202e\u2066-\u2069\u0000-\u0008]');
  static final _code = RegExp(
    r'^\s*(?:\x60|(?:const|var|let|return|class|def|import|function)\s|[A-Z0-9_-]{4,}\s*$|[\w.]+\(.*\);?|[\w.]+\s*=[^=]+\s*$)|[{};=]\s*$',
    dotAll: true,
  );
  static ProtectedMessage? parse(String input) {
    if (_unsafe.hasMatch(input) || _code.hasMatch(input)) return null;
    final tokens = <String>[];
    final masked = input.replaceAllMapped(_protected, (m) {
      tokens.add(m[0]!);
      return '⟦${tokens.length}⟧';
    });
    if (!RegExp(r'\p{L}', unicode: true).hasMatch(masked)) return null;
    return ProtectedMessage._(masked, tokens);
  }

  static final _marker = RegExp(r'⟦[0-9]+⟧');
  static final _numeric = RegExp(r'^[0-9]+(?::[0-9]+)*$');
  static final _attached = RegExp(
    r'[\p{L}\p{M}_]⟦|⟧[\p{L}\p{M}_]',
    unicode: true,
  );

  Future<TranslationReply> translate(
    TranslationEngine engine,
    TranslationDirection direction, {
    required bool Function() isCurrent,
  }) async {
    const failed = TranslationReply(TranslationStatus.failed);
    const stale = TranslationReply(TranslationStatus.stale);
    if (!isCurrent()) return stale;
    final first = await engine.run(
      TranslationRequest(TranslationAction.translate, direction, masked),
    );
    if (!isCurrent()) return stale;
    if (first.status != TranslationStatus.ok) return first;
    final value = first.text;
    if (value == null || value.trim().isEmpty) return failed;
    final text = restore(value);
    if (text != null) return TranslationReply(TranslationStatus.ok, text);

    // Some models damage bracketed markers. Retry once with distinct
    // three-digit stand-ins, keeping the complete sentence for unit context.
    if (direction != TranslationDirection.hindiToEnglish ||
        tokens.isEmpty ||
        !tokens.every(_numeric.hasMatch) ||
        _attached.hasMatch(masked)) {
      return failed;
    }
    final used = tokens.toSet();
    final aliases = <String>[];
    for (var n = 731; aliases.length < tokens.length && n <= 999; n++) {
      if (!used.contains('$n')) aliases.add('$n');
    }
    if (aliases.length != tokens.length) return failed;
    var index = 0;
    final retry = masked.replaceAllMapped(_marker, (_) => aliases[index++]);
    final input = parse(retry);
    if (input?.masked != masked || !listEquals(input?.tokens, aliases)) {
      return failed;
    }
    final second = await engine.run(
      TranslationRequest(TranslationAction.translate, direction, retry),
    );
    if (!isCurrent()) return stale;
    if (second.status != TranslationStatus.ok) return second;
    final output = parse(second.text ?? '');
    if (output == null ||
        !listEquals(output.tokens, aliases) ||
        _attached.hasMatch(output.masked)) {
      return failed;
    }
    final restored = restore(output.masked);
    return restored == null
        ? failed
        : TranslationReply(TranslationStatus.ok, restored);
  }

  // Re-mask after restoration to catch changed boundaries and invented tokens.
  String? restore(String value) {
    int i = 0;
    final text = value.replaceAllMapped(
      _marker,
      (m) => i < tokens.length ? tokens[i++] : '',
    );
    final check = parse(text);
    return check?.masked == value && listEquals(check?.tokens, tokens)
        ? text
        : null;
  }
}

class TranslationScope extends StatefulWidget {
  const TranslationScope({
    super.key,
    required this.revision,
    required this.blocked,
    required this.child,
    this.engine,
  });
  final Object revision;
  final bool blocked;
  final Widget child;
  @visibleForTesting
  final TranslationEngine? engine;
  @override
  State<TranslationScope> createState() => _TranslationScopeState();
}

class _TranslationScopeState extends State<TranslationScope>
    with WidgetsBindingObserver {
  static const enabled = translationEnabled;
  bool foreground =
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  _Room? room;
  void refresh() {
    room?.dispose();
    room = (enabled || widget.engine != null) && !widget.blocked && foreground
        ? _Room(widget.engine ?? const NativeTranslation())
        : null;
  }

  @override
  void initState() {
    super.initState();
    if (enabled || widget.engine != null) {
      WidgetsBinding.instance.addObserver(this);
    }
    refresh();
  }

  @override
  void didUpdateWidget(TranslationScope old) {
    super.didUpdateWidget(old);
    if (widget.revision != old.revision ||
        widget.blocked != old.blocked ||
        widget.engine != old.engine) {
      refresh();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (foreground != (state == AppLifecycleState.resumed)) {
      setState(() {
        foreground = !foreground;
        refresh();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    room?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _Access(room: room, child: widget.child);
}

class _Access extends InheritedWidget {
  const _Access({required this.room, required super.child});
  final _Room? room;
  @override
  bool updateShouldNotify(_Access old) => old.room != room;
}

class _Room extends ChangeNotifier {
  _Room(this.engine);
  final TranslationEngine engine;
  // The enclosing scope owns account generation, room instance and title.
  final results = <(String, String, TranslationDirection), String>{};
  Object? owner;
  TranslationRequest? active;
  @override
  void dispose() {
    cancel();
    super.dispose();
  }

  void cancel() {
    final job = active;
    active = null;
    owner = null;
    if (job != null) {
      unawaited(_cancel(job));
    }
  }

  Future<void> _cancel(TranslationRequest job) async {
    try {
      final reply = await engine.run(
        TranslationRequest(TranslationAction.cancel, job.direction),
      );
      if (reply.status == TranslationStatus.cancelled) LocalJob.release(job);
    } catch (_) {
      // Without confirmation, the original operation still owns the slot.
    }
  }

  Future<TranslationReply> run(
    Object caller,
    String id,
    String original,
    ProtectedMessage safe,
    TranslationDirection direction,
    TranslationAction action, {
    required bool manage,
  }) async {
    if (active != null) return const TranslationReply(TranslationStatus.busy);
    final request = TranslationRequest(action, direction);
    if (!LocalJob.tryAcquire(request)) {
      return const TranslationReply(TranslationStatus.busy);
    }
    active = request;
    owner = caller;
    try {
      if (action == TranslationAction.remove ||
          action == TranslationAction.download) {
        // A pack can serve both directions. Invalidate other bubbles' snapshots
        // before starting, as a cancelled job may still change device storage.
        if (action == TranslationAction.remove) results.clear();
        notifyListeners();
      }
      var result = await engine.run(request);
      if (active != request) {
        return const TranslationReply(TranslationStatus.stale);
      }
      if ((action == TranslationAction.check ||
              action == TranslationAction.download) &&
          result.status == TranslationStatus.available) {
        if (manage) return result;
        result = await safe.translate(
          engine,
          direction,
          isCurrent: () => active == request,
        );
        if (active != request) {
          return const TranslationReply(TranslationStatus.stale);
        }
        if (result.status == TranslationStatus.ok) {
          final text = result.text;
          if (text == null) {
            return const TranslationReply(TranslationStatus.failed);
          }
          results.removeWhere((key, _) => key.$1 == id);
          if (results.length >= 200) results.remove(results.keys.first);
          results[(id, original, direction)] = text;
          return TranslationReply(TranslationStatus.ok, text);
        }
      }
      // A status or pack call must never produce displayable text.
      if (result.status == TranslationStatus.ok ||
          result.status == TranslationStatus.available) {
        return const TranslationReply(TranslationStatus.failed);
      }
      return result;
    } catch (_) {
      return const TranslationReply(TranslationStatus.failed);
    } finally {
      LocalJob.release(request);
      if (active == request) {
        active = null;
        owner = null;
      }
    }
  }
}

class MessageTranslation extends StatelessWidget {
  const MessageTranslation({super.key, required this.id, required this.text});
  final String id, text;
  // Filter letters outside the pilot scripts, without guessing the language
  // of Latin, Devanagari, or mixed input. Ignore protected spans.
  static final _otherScript = RegExp(
    r'(?!\p{Script=Latin}|\p{Script=Devanagari})\p{L}',
    unicode: true,
  );
  @override
  Widget build(BuildContext context) {
    final room = context.dependOnInheritedWidgetOfExactType<_Access>()?.room;
    final safe = room == null ? null : ProtectedMessage.parse(text);
    if (room == null ||
        safe == null ||
        TranslationDirection.candidates.isEmpty ||
        _otherScript.hasMatch(safe.masked)) {
      return const SizedBox.shrink();
    }
    return _Actions(
      key: _MessageKey((room, id, text)),
      room: room,
      id: id,
      text: text,
      safe: safe,
    );
  }
}

// Widget diagnostics must not stringify message content or identifiers.
class _MessageKey extends ValueKey<(_Room, String, String)> {
  const _MessageKey(super.value);
  @override
  String toString() => '[message translation]';
}

class _Actions extends StatefulWidget {
  const _Actions({
    super.key,
    required this.room,
    required this.id,
    required this.text,
    required this.safe,
  });
  final _Room room;
  final String id, text;
  final ProtectedMessage safe;
  @override
  State<_Actions> createState() => _ActionsState();
}

class _ActionsState extends State<_Actions> {
  bool open = false, working = false, manage = false;
  late TranslationDirection direction;
  TranslationReply? reply;
  bool get android => defaultTargetPlatform == TargetPlatform.android;
  @override
  void initState() {
    super.initState();
    widget.room.addListener(packChanged);
    for (final pair in TranslationDirection.candidates) {
      final text = widget.room.results[(widget.id, widget.text, pair)];
      if (text != null) {
        direction = pair;
        reply = TranslationReply(TranslationStatus.ok, text);
        break;
      }
    }
  }

  void packChanged() {
    if (reply == null) return;
    if (reply?.status == TranslationStatus.ok &&
        widget.room.results.containsKey((widget.id, widget.text, direction))) {
      return;
    }
    setState(() => reply = null);
  }

  final Object owner = Object();
  @override
  void dispose() {
    widget.room.removeListener(packChanged);
    if (widget.room.owner == owner) widget.room.cancel();
    super.dispose();
  }

  void keepOriginal() {
    widget.room.results.removeWhere((key, _) => key.$1 == widget.id);
    setState(() {
      reply = null;
      manage = false;
      open = false;
    });
  }

  Future<void> run(
    TranslationDirection pair, [
    TranslationAction action = TranslationAction.check,
  ]) async {
    if (working) return;
    if (!manage && action == TranslationAction.check) {
      final cached = widget.room.results[(widget.id, widget.text, pair)];
      if (cached != null) {
        setState(() {
          direction = pair;
          reply = TranslationReply(TranslationStatus.ok, cached);
          open = false;
        });
        return;
      }
      // A failed correction must not bring the previous choice back on scroll.
      widget.room.results.removeWhere((key, _) => key.$1 == widget.id);
    }
    setState(() {
      working = true;
      direction = pair;
      reply = null;
    });
    final result = await widget.room.run(
      owner,
      widget.id,
      widget.text,
      widget.safe,
      direction,
      action,
      manage: manage,
    );
    if (mounted) {
      setState(() {
        working = false;
        reply = result;
        open = manage || result.status == TranslationStatus.missing;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = reply?.status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (working)
          TextButton(
            onPressed: widget.room.cancel,
            child: const Text('Cancel translation'),
          )
        else
          TextButton(
            onPressed: () => setState(() {
              open = !open;
              manage = false;
              if (status != TranslationStatus.ok) reply = null;
            }),
            child: Text(open ? 'Close translation' : 'Translate'),
          ),
        if (open && !working) ...[
          Text(
            'Translation runs on this phone. Room chat still uses the network. '
            '${android ? 'Google ML Kit' : 'Apple Translation'} may collect usage metadata. '
            'Downloading a language pack uses network and device storage. '
            '${manage ? 'Check a direction without translating this message.' : 'Choose the original language. Mixed text and Romanized Hindi may translate poorly. If unsure, keep the original.'}',
          ),
          Wrap(
            children: [
              for (final pair in TranslationDirection.candidates)
                TextButton(
                  onPressed: () => run(pair),
                  child: Text(manage ? 'Check ${pair.label}' : pair.label),
                ),
              if (status == TranslationStatus.missing)
                TextButton(
                  onPressed: () => run(direction, TranslationAction.download),
                  child: Text(
                    android
                        ? 'Download on Wi-Fi (about 30 MB)'
                        : 'Review system download',
                  ),
                ),
              if (android &&
                  (status == TranslationStatus.available ||
                      status == TranslationStatus.ok))
                TextButton(
                  onPressed: () => run(direction, TranslationAction.remove),
                  child: const Text('Remove Hindi pack'),
                ),
              TextButton(
                onPressed: () => setState(() {
                  manage = !manage;
                  reply = null;
                }),
                child: Text(
                  manage ? 'Choose languages' : 'Manage language packs',
                ),
              ),
              TextButton(
                onPressed: keepOriginal,
                child: const Text('Keep original'),
              ),
            ],
          ),
        ],
        if (status != null)
          Semantics(
            liveRegion: true,
            child: Text(switch (status) {
              TranslationStatus.ok =>
                '${direction.to} translation\n${reply!.text!}${android ? '\nTranslated by Google' : ''}',
              TranslationStatus.available =>
                '${direction.label} is installed on this device.',
              TranslationStatus.missing =>
                '${direction.label} needs a download.',
              TranslationStatus.removed => 'Hindi pack removed.',
              TranslationStatus.unsupported =>
                '${direction.label} is unavailable on this device.',
              TranslationStatus.busy => 'Translation busy. Try again later.',
              TranslationStatus.failed => 'Translation failed. Check storage and connection for downloads.',
              _ => 'Translation cancelled.',
            }),
          ),
      ],
    );
  }
}
