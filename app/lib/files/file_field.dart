import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'file_player.dart';
import 'local_video.dart';

/// Picks the host's own video while setting up a room, and names it.
class FileField extends StatefulWidget {
  const FileField({
    super.key,
    required this.video,
    required this.title,
    required this.enabled,
    required this.onChosen,
    required this.onTitle,
  });
  final LocalVideo? video;
  final TextEditingController title;
  final bool enabled;
  final ValueChanged<LocalVideo> onChosen;
  final VoidCallback onTitle;

  @override
  State<FileField> createState() => _FileFieldState();
}

class _FileFieldState extends State<FileField> {
  bool _checking = false;
  bool _open = false;
  String? _error;

  Future<void> _choose() async {
    if (_open) return;
    _open = true;
    setState(() => _error = null);
    try {
      final video = await FileAccessScope.of(context).choose(
        onPicked: () {
          if (mounted) setState(() => _checking = true);
        },
      );
      if (!mounted || video == null) return;
      // Keep a name the host typed, but not the previous file's.
      final before = widget.video?.title ?? '';
      if (widget.title.text.trim().isEmpty || widget.title.text == before) {
        widget.title.text = video.title;
      }
      widget.onChosen(video);
    } on FilePlayerException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      _open = false;
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    final onChoose = widget.enabled && !_checking ? _choose : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GroupCard(
          children: [
            ListRow(
              leading: const IconTile(Icons.video_file_outlined),
              title: _checking
                  ? context.text.fileCheckingTheVideo
                  : video == null
                  ? context.text.fileChooseAVideo
                  : video.name.isEmpty
                  ? context.text.fileYourVideo
                  : video.name,
              subtitle: video == null
                  ? context.text.fileFromThisPhone
                  : context.text.fileLengthTapToChange(
                      formatClock(video.length.inMilliseconds / 1000),
                    ),
              trailing: _checking
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.chevron_right_rounded),
              onTap: onChoose,
            ),
          ],
        ),
        if (_error case final error?)
          Semantics(
            liveRegion: true,
            child: HelperText(
              error,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        HelperText(context.text.fileFriendsOpenTheirOwnCopy),
        if (video != null) ...[
          const SizedBox(height: 18),
          GlassField(
            controller: widget.title,
            enabled: widget.enabled,
            label: context.text.commonWhatAreYouWatching,
            hint: context.text.fileEGOurHolidayFilm,
            icon: Icons.movie_outlined,
            textInputAction: TextInputAction.next,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => widget.onTitle(),
          ),
        ],
      ],
    );
  }
}
