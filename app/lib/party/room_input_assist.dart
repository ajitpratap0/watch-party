import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import 'title_classifier.dart';

const roomInputAssistEnabled =
    kDebugMode && bool.fromEnvironment('WP_INPUT_ASSIST');

typedef RoomShare = ({String url, String? title});
final _url = RegExp(r'https://[^\s]+', caseSensitive: false);
final _blocked = RegExp(
  r'[\x00-\x08\x0b\x0c\x0e-\x1f\u202a-\u202e\u2066-\u2069\\]',
);
final _otherLinks = RegExp(
  r'://|\bwww\.|\b[\w-]+\.[a-z]{2,}\b',
  caseSensitive: false,
);

/// A title can only come from visible text outside a verified URL.
RoomShare? roomShare(String text, StreamingApp app) {
  try {
    return _roomShare(text, app);
  } on FormatException {
    // Uri decodes path and query components lazily, even after tryParse.
    return null;
  }
}

RoomShare? _roomShare(String text, StreamingApp app) {
  if (text.length > 2048 || _blocked.hasMatch(text)) return null;
  final matches = _url.allMatches(text);
  if (matches.length != 1) return null;
  final match = matches.single;
  if (match.start > 0 && text[match.start - 1].trim().isNotEmpty) return null;
  final raw = match[0]!;
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.authority.contains('@') ||
      uri.host.isEmpty) {
    return null;
  }
  final context = text.replaceRange(match.start, match.end, ' ').trim();
  if (_otherLinks.hasMatch(context)) return null;
  final String url;
  if (app == StreamingApp.youtube) {
    if (!const {
      'youtube.com',
      'www.youtube.com',
      'm.youtube.com',
      'youtu.be',
    }.contains(uri.host)) {
      return null;
    }
    final ids = uri.queryParametersAll['v'];
    final String id;
    if (uri.host == 'youtu.be' && uri.pathSegments.length == 1 && ids == null) {
      id = uri.pathSegments.single;
    } else if (uri.host != 'youtu.be' &&
        uri.path == '/watch' &&
        ids?.length == 1) {
      id = ids!.single;
    } else if (uri.host != 'youtu.be' &&
        uri.pathSegments.length == 2 &&
        const {'shorts', 'embed', 'live'}.contains(uri.pathSegments.first) &&
        ids == null) {
      id = uri.pathSegments.last;
    } else {
      return null;
    }
    if (!RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) ||
        YoutubePlayerController.convertUrlToId(raw) != id) {
      return null;
    }
    url = 'https://youtu.be/$id';
  } else {
    final companion = CompanionApp.forAppId(app.id);
    final ref = companion?.refFromLink(raw);
    if (companion == null || ref == null) return null;
    url = companion.launchUri('${companion.prefix}:$ref').toString();
  }
  return (url: url, title: context.isEmpty ? null : suggestedTitle(context));
}

/// Contextual, explicit suggestions. Never edit a custom room name.
class RoomInputAssist extends StatelessWidget {
  const RoomInputAssist({
    super.key,
    required this.app,
    required this.link,
    required this.show,
    required this.room,
    required this.defaultRoom,
    required this.onApply,
  });
  final StreamingApp app;
  final TextEditingController link, room;
  final TextEditingController? show;
  final String defaultRoom;
  final VoidCallback onApply;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([link, show, room]),
    builder: (context, _) {
      final before = (link.value, show?.value, room.value);
      if (!link.value.composing.isCollapsed ||
          !(show?.value.composing.isCollapsed ?? true) ||
          !room.value.composing.isCollapsed) {
        return const SizedBox.shrink();
      }
      final share = roomShare(link.text, app);
      final current = show?.text.trim() ?? '';
      final title = current.isEmpty
          ? share?.title
          : current.length <= 100
          ? suggestedTitle(current)
          : null;
      final fillShow = show != null && current.isEmpty && title != null;
      final fillRoom =
          title != null &&
          title.length <= 80 &&
          (room.text.trim().isEmpty || room.text == defaultRoom) &&
          room.text != title;
      final clean = share != null && share.url != link.text.trim();
      if (!fillRoom && !fillShow && !clean) return const SizedBox.shrink();
      final targets = [if (fillShow) 'title', if (fillRoom) 'room name'];
      final label = targets.isEmpty
          ? 'Use clean link'
          : 'Use “$title” for ${targets.join(' and ')}';
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          icon: const Icon(Icons.auto_awesome_outlined, size: 18),
          label: Text(label),
          onPressed: () {
            if (!context.mounted ||
                ModalRoute.isCurrentOf(context) == false ||
                before != (link.value, show?.value, room.value)) {
              return;
            }
            if (clean) link.text = share.url;
            if (fillShow) show!.text = title;
            if (fillRoom) room.text = title;
            onApply();
          },
        ),
      );
    },
  );
}
