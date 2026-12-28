import '../../sync/protocol.dart' show maxTitleLength;

const _service = r'(?:netflix|youtube|prime video|disney\+|jiohotstar)';
final _serviceLine = RegExp(
  '^$_service'
  r'$',
  caseSensitive: false,
);
final _suffix = RegExp(
  r'\s+(on|[-–—|])\s+'
  '$_service'
  r'[!.:]?$',
  caseSensitive: false,
);
final _intro = RegExp(r'^(?:watch|check out)\s+', caseSensitive: false);
final _unsafe = RegExp(
  r'[\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}@<>/\\=]|[\p{L}\d]\.\p{L}{2,}|\p{N}(?:[\s().+-]*\p{N}){4}',
  unicode: true,
);
final _private = RegExp(
  r'\b(?:password|passcode|pin|otp|login|secret|account|address|phone|email|bank|private|invite|code|token|credential|contact|verification)\b',
  caseSensitive: false,
);
final _generic = RegExp(
  r'^(?:watch|check out|this|this (?:video|show|movie|series|out)|video|movie|show|trailer|on netflix|on youtube)$',
  caseSensitive: false,
);
final _chat = RegExp(
  r'\b(?:i|we|you|my|me|your|our|hey|hi|please|pls|call|meet|send|text|tonight|thanks|can|let.s|this|join|check|share|link)\b|[?!]',
  caseSensitive: false,
);
final _word = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
final _upper = RegExp(r'^[\p{Lu}\p{Lt}\p{N}]', unicode: true);
const _minor = {'a', 'an', 'of', 'the', 'and', 'to', 'in', 'on', 'for'};

/// Shared by the offline trainer and inference. Only one substantive line
/// is allowed. Never select a title out of a longer conversation.
({String title, List<int> features})? titleCandidate(String context) {
  if (context.length > 512) return null;
  var branded = false;
  String? line;
  for (final raw in context.split(RegExp(r'\r?\n'))) {
    if (_unsafe.hasMatch(raw) || _private.hasMatch(raw)) return null;
    final value = raw.trim();
    if (value.isEmpty) continue;
    if (_serviceLine.hasMatch(value)) {
      if (branded) return null;
      branded = true;
    } else {
      if (line != null) return null;
      line = value;
    }
  }
  if (line == null) return null;
  final suffix = _suffix.firstMatch(line);
  if (suffix != null) {
    if (branded) return null;
    branded = true;
    line = line.substring(0, suffix.start).trim();
    if (suffix[1]!.toLowerCase() == 'on') {
      line = line.replaceFirst(_intro, '').trim();
    }
  }
  final quoted =
      line.length >= 2 &&
      ((line.startsWith('“') && line.endsWith('”')) ||
          (line.startsWith('"') && line.endsWith('"')));
  if (quoted) line = line.substring(1, line.length - 1).trim();
  if (line.length > maxTitleLength ||
      // Eight-character codes use the SyncRoom invite alphabet. Keep
      // this pure Dart so the trainer does not import platform plugins.
      RegExp(r'^[2-9ABCDEFGHJKMNPQRSTUVWXYZ]{8}$')
          .hasMatch(line.toUpperCase()) ||
      _generic.hasMatch(line) ||
      _serviceLine.hasMatch(line) ||
      RegExp(
        r"\s+(?:on|[-–—|])\s+"
        "$_service",
        caseSensitive: false,
      ).hasMatch(line) ||
      RegExp(r'["“”|]').hasMatch(line) ||
      RegExp(r'^[A-Z0-9_-]*\d[A-Z0-9_-]{3,}$').hasMatch(line) ||
      !RegExp(r'\p{L}', unicode: true).hasMatch(line)) {
    return null;
  }
  final words = _word.allMatches(line).map((m) => m[0]!).toList();
  final titleCase =
      _upper.hasMatch(words.first) &&
      words.every((word) => _upper.hasMatch(word) || _minor.contains(word));
  return (
    title: line,
    features: [
      1, // bias
      if (branded) 1 else 0,
      if (quoted) 1 else 0,
      if (titleCase) 1 else 0,
      if (_chat.hasMatch(line)) 1 else 0,
      if (words.length > 6) 1 else 0,
    ],
  );
}
