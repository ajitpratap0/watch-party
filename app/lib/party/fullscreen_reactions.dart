import 'package:material_ui/material_ui.dart';

import '../sync/protocol.dart' show ReactionReceived;
import 'reaction_overlay.dart';

/// Reactions while YouTube is full screen. They stay in the black bars beside
/// or below the video, because YouTube forbids drawing over its player. A
/// screen that the video fills has no bars, so it shows none.
class FullscreenReactions extends StatelessWidget {
  const FullscreenReactions({super.key, required this.reactions});
  final Stream<ReactionReceived> reactions;

  /// The plugin always fits a 16:9 player to the screen.
  static const aspectRatio = 16 / 9;

  /// Smallest bar that holds an emoji and its sway.
  static const minBar = 44.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final side = (box.maxWidth - box.maxHeight * aspectRatio) / 2;
      if (side >= minBar) {
        return ReactionOverlay(
          reactions: reactions,
          maxVisible: 5,
          laneWidth: side,
        );
      }
      final below = (box.maxHeight - box.maxWidth / aspectRatio) / 2;
      if (below < minBar * 2) return const SizedBox.shrink();
      return Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          height: below,
          child: ReactionOverlay(reactions: reactions, maxVisible: 5),
        ),
      );
    },
  );
}
