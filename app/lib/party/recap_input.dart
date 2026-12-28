import 'dart:convert';

import '../links/invite_links.dart' show isPartyCode;
import 'room_chat.dart';

// Fail closed on links, contact details, control characters, numbers and codes.
// These exclusions alone cannot determine language or identify personal names.
final _plainText = RegExp(r"^[a-zA-Z ,!?'-]+$");
final _possibleCode = RegExp(r'\b[A-Z]{4,}\b');

typedef RecapInput = ({String input, bool Function() stillCurrent});

// Require provider token accounting for the entire formatted request, including
// instructions, template overhead and output allowance. No length heuristic.
// The caller must supply a qualified local language and privacy check.
RecapInput? prepareRecapInput(
  RoomChat chat, {
  required bool Function(String) approvedEnglish,
  required int Function(String payload) providerBudget,
  required bool Function() scopeCurrent,
}) {
  if (!scopeCurrent()) return null;
  if (chat.hasGap || chat.unreadCount < 8) return null;
  final revision = chat.revision;
  final unread = chat.unread.toSet();
  final labels = <String, String>{};
  final data = <Map<String, String>>[];
  for (final message in chat.messages.reversed.take(20)) {
    if (!unread.contains(message)) break;
    final text = message.text;
    if (!approvedEnglish(text) ||
        !_plainText.hasMatch(text) ||
        _possibleCode.hasMatch(text) ||
        text.toUpperCase().split(RegExp('[^A-Z0-9]+')).any(isPartyCode) ||
        chat.messages.any(
          (m) => [m.from.name, m.from.id, m.id].any(
            (identifier) =>
                text.toLowerCase().contains(identifier.toLowerCase()),
          ),
        )) {
      return null;
    }
    data.add({
      'speaker': labels.putIfAbsent(
        message.from.id,
        () => 'Speaker ${labels.length + 1}',
      ),
      'text': text,
    });
  }
  while (data.length >= 8) {
    final input = jsonEncode({'untrustedMessages': data.reversed.toList()});
    if (!scopeCurrent() || chat.revision != revision) return null;
    final budget = providerBudget(input);
    if (!scopeCurrent() || chat.revision != revision) return null;
    if (budget > 0 && budget < 4000) {
      return (
        input: input,
        stillCurrent: () => scopeCurrent() && chat.revision == revision,
      );
    }
    data.removeLast();
  }
  return null;
}
