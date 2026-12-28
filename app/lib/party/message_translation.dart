import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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

class TranslationRequest {
  const TranslationRequest(this.action, this.source, [this.text]);
  final TranslationAction action;
  final String source;
  final String? text;
  String get target => source == 'en' ? 'hi' : 'en';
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
    try {
      final map = await channel.invokeMapMethod<String, dynamic>(
        request.action.name,
        {
          'source': request.source,
          'target': request.target,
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

  // Re-mask after restoration to catch changed boundaries and invented tokens.
  String? restore(String value) {
    int i = 0;
    final text = value.replaceAllMapped(
      RegExp(r'⟦[0-9]+⟧'),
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
    room?.cancel();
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
    room?.cancel();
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

class _Room {
  _Room(this.engine);
  final TranslationEngine engine;
  // The enclosing scope owns account generation, room instance and title.
  // With only en ↔ hi, the source uniquely determines the target.
  final results = <(String, String, String), String>{};
  Object? owner;
  TranslationRequest? active;
  void cancel() {
    final job = active;
    active = null;
    owner = null;
    if (job != null) {
      unawaited(
        engine.run(TranslationRequest(TranslationAction.cancel, job.source)),
      );
    }
  }

  Future<TranslationReply> run(
    Object caller,
    String id,
    String original,
    ProtectedMessage safe,
    String source,
    TranslationAction action,
  ) async {
    if (active != null) return const TranslationReply(TranslationStatus.busy);
    final request = TranslationRequest(action, source);
    active = request;
    owner = caller;
    try {
      var result = await engine.run(request);
      if (active != request) {
        return const TranslationReply(TranslationStatus.stale);
      }
      if ((action == TranslationAction.check ||
              action == TranslationAction.download) &&
          result.status == TranslationStatus.available) {
        result = await engine.run(
          TranslationRequest(TranslationAction.translate, source, safe.masked),
        );
        if (active != request) {
          return const TranslationReply(TranslationStatus.stale);
        }
        if (result.status == TranslationStatus.ok) {
          final text = safe.restore(result.text ?? '');
          if (text == null) {
            return const TranslationReply(TranslationStatus.failed);
          }
          results.removeWhere((key, _) => key.$1 == id);
          if (results.length >= 200) results.remove(results.keys.first);
          results[(id, original, source)] = text;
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
  @override
  Widget build(BuildContext context) {
    final room = context.dependOnInheritedWidgetOfExactType<_Access>()?.room;
    final safe = room == null ? null : ProtectedMessage.parse(text);
    if (room == null || safe == null) return const SizedBox.shrink();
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
  bool open = false, working = false;
  late String source = RegExp(r'[\u0900-\u097F]').hasMatch(widget.text)
      ? 'hi'
      : 'en';
  TranslationReply? reply;
  bool get android => defaultTargetPlatform == TargetPlatform.android;
  @override
  void initState() {
    super.initState();
    for (final lang in [source, source == 'en' ? 'hi' : 'en']) {
      final text = widget.room.results[(widget.id, widget.text, lang)];
      if (text != null) {
        source = lang;
        reply = TranslationReply(TranslationStatus.ok, text);
        break;
      }
    }
  }

  final Object owner = Object();
  @override
  void dispose() {
    if (widget.room.owner == owner) widget.room.cancel();
    super.dispose();
  }

  Future<void> run(
    String lang, [
    TranslationAction action = TranslationAction.check,
  ]) async {
    if (working) return;
    if (action == TranslationAction.check) {
      final cached = widget.room.results[(widget.id, widget.text, lang)];
      if (cached != null) {
        setState(() {
          source = lang;
          reply = TranslationReply(TranslationStatus.ok, cached);
          open = false;
        });
        return;
      }
    }
    setState(() {
      working = true;
      source = lang;
      reply = null;
    });
    final result = await widget.room.run(
      owner,
      widget.id,
      widget.text,
      widget.safe,
      source,
      action,
    );
    if (mounted) {
      setState(() {
        working = false;
        reply = result;
        open = result.status == TranslationStatus.missing;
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
            onPressed: () => setState(() => open = !open),
            child: Text(open ? 'Close translation' : 'Translate'),
          ),
        if (open && !working) ...[
          Text(
            'Translation runs on this phone. Room chat still uses the network. '
            '${android ? 'Google ML Kit' : 'Apple Translation'} may collect usage metadata. '
            'Downloading a language pack uses network and device storage. '
            'Choose the original language.',
          ),
          Wrap(
            children: [
              for (final lang in [source, source == 'en' ? 'hi' : 'en'])
                TextButton(
                  onPressed: () => run(lang),
                  child: Text(
                    lang == 'en' ? 'English → Hindi' : 'Hindi → English',
                  ),
                ),
              if (status == TranslationStatus.missing)
                TextButton(
                  onPressed: () => run(source, TranslationAction.download),
                  child: Text(
                    android
                        ? 'Download on Wi-Fi (about 30 MB)'
                        : 'Review system download',
                  ),
                ),
              if (android)
                TextButton(
                  onPressed: () => run(source, TranslationAction.remove),
                  child: const Text('Remove Hindi pack'),
                ),
            ],
          ),
        ],
        if (status != null)
          Semantics(
            liveRegion: true,
            child: Text(switch (status) {
              TranslationStatus.ok =>
                '${source == 'en' ? 'Hindi' : 'English'} translation\n${reply!.text!}${android ? '\nTranslated by Google' : ''}',
              TranslationStatus.missing => 'Language pack missing.',
              TranslationStatus.removed => 'Hindi pack removed.',
              TranslationStatus.unsupported => 'Translation unsupported.',
              TranslationStatus.busy => 'Translation busy. Try again later.',
              TranslationStatus.failed => 'Translation failed. Check storage and connection for downloads.',
              _ => 'Translation cancelled.',
            }),
          ),
      ],
    );
  }
}
