import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../apps/companion.dart';
import '../sync/protocol.dart' show maxTitleLength;
import '../ui/glass.dart';
import 'companion_time.dart';

final _netflix = CompanionApp.forAppId('netflix')!;
const _separator = ' · ';

/// The wire format has just one label. Keep older plain titles intact and
/// remove only the last episode suffix for Netflix search.
String netflixShowName(String title) {
  final end = title.lastIndexOf(_separator);
  return end > 0 ? title.substring(0, end) : title;
}

typedef NetflixTitleSelection = ({
  String title,
  String mediaId,
  double position,
});

/// Media stays local until launch. Neither the pasted URL nor the playback
/// position belongs in room creation, invitation or saved room settings.
class NetflixTitleController extends ChangeNotifier {
  NetflixTitleController({String? initialTitle, String? initialMediaId}) {
    final label = initialTitle?.trim() ?? '';
    _title.text = netflixShowName(label);
    if (_title.text != label) {
      _episode.text = label.substring(_title.text.length + _separator.length);
    }
    if (initialMediaId != null &&
        CompanionApp.forMediaId(initialMediaId) == _netflix) {
      final uri = _netflix.launchUri(initialMediaId);
      if (_netflix.refFromLink(uri.toString()) != null) {
        _link.text = uri.toString();
      }
    }
  }

  final _title = TextEditingController();
  final _episode = TextEditingController();
  final _link = TextEditingController();
  final _time = TextEditingController();
  final _errorKey = GlobalKey();
  bool _submitted = false;

  String get _label {
    final title = _title.text.trim();
    final episode = _episode.text.trim();
    return episode.isEmpty ? title : '$title$_separator$episode';
  }

  // A pasted link in either shared field would otherwise be sent verbatim.
  static final _url = RegExp(
    r'://|\bwww\.|netflix\.com\b|\b[\w.-]+\.[a-z]{2,}[/?#]',
    caseSensitive: false,
  );

  String? get _labelError {
    if (_title.text.trim().isEmpty && _submitted) {
      return appText.netflixAddWhatYoureWatchingOn;
    }
    if (_label.length > maxTitleLength) {
      return appText.netflixShortenTheTitleAndEpisode(maxTitleLength);
    }
    if (_url.hasMatch(_label)) return appText.netflixPutLinksInTheLink;
    return null;
  }

  double? get _position => _time.text.trim().isEmpty
      ? 0
      : parseCompanionStartTime(_time.text.trim());

  void _edited(String _) => notifyListeners();

  NetflixTitleSelection? validate() {
    final position = _position;
    _submitted = true;
    if (_labelError != null || position == null) {
      notifyListeners();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final context = _errorKey.currentContext;
        if (context != null) Scrollable.ensureVisible(context, alignment: .5);
      });
      return null;
    }
    return (
      title: _label,
      mediaId: _netflix.mediaIdFor(
        link: _link.text,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      ),
      position: position,
    );
  }

  @override
  void dispose() {
    _title.dispose();
    _episode.dispose();
    _link.dispose();
    _time.dispose();
    super.dispose();
  }
}

class NetflixTitleEditor extends StatelessWidget {
  const NetflixTitleEditor({
    super.key,
    required this.controller,
    this.enabled = true,
    this.nextAfterLink = false,
  });

  final NetflixTitleController controller;
  final bool enabled;
  final bool nextAfterLink;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final draft = controller;

    Widget field(
      String name,
      TextEditingController input,
      String label,
      String hint,
      IconData icon, {
      bool capitalize = false,
    }) => MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FieldLabel(label),
          GlassField(
            key: ValueKey('$name-netflix'),
            controller: input,
            enabled: enabled,
            hint: hint,
            icon: icon,
            textInputAction: input == draft._link && !nextAfterLink
                ? TextInputAction.done
                : TextInputAction.next,
            textCapitalization: capitalize
                ? TextCapitalization.sentences
                : TextCapitalization.none,
            onChanged: draft._edited,
          ),
        ],
      ),
    );

    Widget error(String message) => Semantics(
      key: draft._errorKey,
      liveRegion: true,
      child: HelperText(message, color: theme.colorScheme.error),
    );

    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) {
        final link = draft._link.text.trim();
        final ref = _netflix.refFromLink(link);
        final labelError = draft._labelError;
        // Under the box that needs the change.
        final title = draft._title.text.trim();
        final onTitle =
            title.isEmpty ||
            draft._episode.text.trim().isEmpty ||
            NetflixTitleController._url.hasMatch(title);
        const gap = SizedBox(height: 18);
        final episode = field(
          'episode',
          draft._episode,
          context.text.netflixEpisodeOptional,
          'S2 E3',
          Icons.tv_rounded,
          capitalize: true,
        );
        final time = field(
          'position',
          draft._time,
          context.text.netflixStartAtOptional,
          '00:00',
          Icons.schedule_rounded,
        );
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        return LayoutBuilder(
          builder: (context, bounds) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field(
                'title',
                draft._title,
                context.text.commonWhatAreYouWatching,
                context.text.netflixShowOrMovie,
                Icons.movie_outlined,
                capitalize: true,
              ),
              if (labelError != null && onTitle) error(labelError),
              gap,
              // Two short answers share a line when their labels fit it.
              if (bounds.maxWidth >= 320 * scale)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: episode),
                    const SizedBox(width: 12),
                    Expanded(child: time),
                  ],
                )
              else ...[
                episode,
                gap,
                time,
              ],
              if (labelError != null) ...[
                if (!onTitle) error(labelError),
              ] else if (draft._title.text.trim().isNotEmpty &&
                  draft._episode.text.trim().isNotEmpty)
                HelperText(draft._label),
              if (labelError == null &&
                  draft._submitted &&
                  draft._position == null)
                error(context.text.commonEnterMmSsOrH)
              else
                HelperText(context.text.netflixStartAtTakesMmSs),
              gap,
              field(
                'link',
                draft._link,
                context.text.netflixNetflixLinkOptional,
                'netflix.com/title/…',
                Icons.link_rounded,
              ),
              HelperText(
                ref != null
                    ? context.text.netflixNetflixComTitleIdCheck(ref)
                    : link.isEmpty
                    ? context.text.netflixNoLinkEveryoneCanSearch
                    : context.text.netflixLinkUnrecognizedSearchByTitle,
              ),
            ],
          ),
        );
      },
    );
  }
}
