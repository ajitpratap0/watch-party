import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../api/api_client.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../links/invite_links.dart';
import '../prefs/app_prefs.dart';
import '../prefs/pending_creation.dart';
import '../sync/protocol.dart' show maxTitleLength;
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'invite_friends.dart';
import 'account_room_guard.dart';
import 'netflix_title_editor.dart';
import 'party_screen.dart';
import 'room_input_assist.dart';

/// The YouTube video id in a link or a bare id, or null.
String? youtubeIdFrom(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  final id = YoutubePlayerController.convertUrlToId(t) ?? t;
  return RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) ? id : null;
}

/// Set up playback and room settings before creating an invitation or launching.
class CreatePartyScreen extends StatefulWidget {
  const CreatePartyScreen({
    super.key,
    required this.api,
    this.userName,
    this.sharedNetflixRef,
  });
  final ApiClient api;

  /// For the default room name ("Kabir's watch party").
  final String? userName;

  /// An untrusted numeric title reference, never the original share payload.
  /// Used once, when opening a new draft.
  final String? sharedNetflixRef;

  @override
  State<CreatePartyScreen> createState() => _CreatePartyScreenState();
}

class _CreatePartyScreenState extends State<CreatePartyScreen> {
  StreamingApp _app = StreamingApp.youtube;
  // Switching services must not reuse a link or title from a different app.
  final _links = <StreamingApp, TextEditingController>{};
  TextEditingController get _link =>
      _links.putIfAbsent(_app, TextEditingController.new);

  /// Companion mode: what everyone plays in their own app.
  late final NetflixTitleController _netflix;
  late final bool _sharedDraft;
  bool _showPicker = true;
  final _showTitles = <StreamingApp, TextEditingController>{};
  TextEditingController get _showTitle =>
      _showTitles.putIfAbsent(_app, TextEditingController.new);
  late final TextEditingController _name;
  late final String _defaultRoom;
  String? _localVideo;
  bool _voice = true;
  bool _chat = true;
  PartyInfo? _party;
  bool _busy = false;
  String? _error;
  String? _videoError;
  CreationSettings? _creationSettings;
  String? _creationKey;
  int? _accountGeneration;
  bool _restored = false;

  bool get _settingsLocked => _busy || _party != null;

  // Older servers accept unknown POST fields but cannot enforce these modes.
  bool get _modesSaved =>
      _party == null || (_party!.chatOn == _chat && _party!.voiceOn == _voice);

  @override
  void initState() {
    super.initState();
    final ref = widget.sharedNetflixRef;
    _sharedDraft = ref != null;
    if (ref != null && RegExp(r'^[0-9]{5,12}$').hasMatch(ref)) {
      _app = StreamingApp.netflix;
      _showPicker = false;
      _netflix = NetflixTitleController(initialMediaId: 'nf:$ref');
    } else {
      _netflix = NetflixTitleController();
    }
    final first = widget.userName?.trim().split(' ').first ?? '';
    _name = TextEditingController(
      text: first.isEmpty ? 'Watch party' : '$first’s watch party',
    );
    _defaultRoom = _name.text;
    _name.addListener(_titleEdited);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_accountGeneration != null) return;
    final pending = PrefsScope.of(context).pendingCreation;
    _accountGeneration = pending.generation;
    // A share is a separate intent even if the saved room settings match.
    // Never read or replace the one persistent retry, even after changing apps.
    if (_sharedDraft) return;
    final restored = pending.restore(widget.api.base);
    if (restored == null) return;
    final settings = restored.settings;
    _name.text = settings.$1;
    _app = StreamingApp.byId(settings.$2)!;
    _chat = settings.$3;
    _voice = settings.$4;
    _creationSettings = settings;
    _creationKey = restored.key;
    _restored = true;
  }

  void _edited() {
    if (!mounted || _settingsLocked || _creationKey == null) return;
    final key = _creationKey;
    _creationSettings = null;
    _creationKey = null;
    _restored = false;
    if (_sharedDraft) return;
    unawaited(
      PrefsScope.of(context).pendingCreation
          .clear(key: key)
          .catchError((Object _) {}),
    );
  }

  void _titleEdited() {
    if (_creationSettings != null && _creationSettings!.$1 != _title) _edited();
  }

  @override
  void dispose() {
    _name.removeListener(_titleEdited);
    for (final controller in [..._links.values, ..._showTitles.values]) {
      controller.dispose();
    }
    _netflix.dispose();
    _name.dispose();
    super.dispose();
  }

  String get _title =>
      _name.text.trim().isEmpty ? 'Watch party' : _name.text.trim();

  /// The room is created on first need (Invite or Launch), once.
  Future<PartyInfo?> _ensureParty() async {
    if (_busy) return null;
    if (_app.playsInApp &&
        _link.text.trim().isNotEmpty &&
        youtubeIdFrom(_link.text) == null) {
      setState(() {
        _videoError =
            'Enter a valid YouTube link or video ID, or leave it blank.';
      });
      return null;
    }
    final prefs = PrefsScope.of(context);
    final pending = prefs.pendingCreation;
    if (!prefs.roomsAllowed || _accountGeneration != pending.generation) {
      setState(() => _error = 'Your account changed. Go back and start again.');
      return null;
    }
    if (_party != null) return _modesSaved ? _party : null;
    setState(() {
      _busy = true;
      _error = null;
    });
    final generation = pending.generation;
    final api = widget.api;
    bool current() =>
        mounted &&
        pending.generation == generation &&
        identical(widget.api, api);
    try {
      // Retain an intent across an uncertain response. An edited room is a
      // separate intent, even if an earlier request reached the Worker.
      final settings = (_title, _app.id, _chat, _voice);
      final persist = !_sharedDraft && pending.account != null;
      if (persist) {
        _creationKey = await pending.begin(api.base, settings);
      } else if (_creationSettings != settings) {
        _creationKey = PendingCreation.newKey();
      }
      _creationSettings = settings;
      if (!current()) return null;
      final key = _creationKey!;
      final p = await api.createParty(
        title: _title,
        idempotencyKey: key,
        appId: _app.id,
        chatOn: _chat,
        voiceOn: _voice,
      );
      if (!current()) return null;
      if (persist) {
        if (!pending.isCurrent(generation, key)) return null;
        await pending.clear(key: key);
        if (!current()) return null;
      }
      setState(() {
        _party = p;
        if (!_modesSaved) {
          _error =
              'This server did not save your chat or voice settings. '
              'Start a new room with both modes on, or update the server '
              'before inviting anyone.';
        }
      });
      if (!_modesSaved) return null;
      // Invite and Launch both commit the same room. Keep both actions
      // disabled until its account-scoped shortcut has been saved.
      await prefs.rememberRoom(p.id, p.title);
      return current() ? p : null;
    } catch (e) {
      if (current()) {
        setState(() {
          _error = e is ApiTimeoutException
              ? 'Couldn’t confirm the room. Retry here with the same settings. '
                    'Older servers may create another room.'
              : 'Couldn’t open a room. Try again.';
        });
      }
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _invite() async {
    FocusScope.of(context).unfocus();
    final p = await _ensureParty();
    if (p == null ||
        !mounted ||
        ModalRoute.isCurrentOf(context) == false ||
        _accountGeneration !=
            PrefsScope.of(context).pendingCreation.generation) {
      return;
    }
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => AccountRoomGuard(
        prefs: prefs,
        generation: generation,
        builder: (_, current) => InviteSheet(
          code: p.id,
          title: p.title,
          api: widget.api,
          isCurrent: current,
        ),
      ),
    );
  }

  /// The registry entry when the picked app runs in companion mode.
  CompanionApp? get _companion =>
      _app.playsInApp ? null : CompanionApp.forAppId(_app.id);

  Future<void> _launch() async {
    FocusScope.of(context).unfocus();
    final companion = _companion;
    final String? videoId;
    String? title;
    double? position;
    if (_app == StreamingApp.netflix) {
      final selection = _netflix.validate();
      if (selection == null) return;
      videoId = selection.mediaId;
      title = selection.title;
      position = selection.position;
    } else if (companion != null) {
      final showTitle = _showTitle.text.trim();
      if (showTitle.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Add what you’re watching on ${_app.name}.')),
        );
        return;
      }
      videoId = companion.mediaIdFor(
        link: _link.text,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      title = showTitle.length > maxTitleLength
          ? showTitle.substring(0, maxTitleLength)
          : showTitle;
    } else {
      videoId = youtubeIdFrom(_link.text);
    }
    final p = await _ensureParty();
    if (p == null ||
        !mounted ||
        ModalRoute.isCurrentOf(context) == false ||
        _accountGeneration !=
            PrefsScope.of(context).pendingCreation.generation) {
      return;
    }
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) {
          if (!prefs.roomsAllowed || prefs.accountGeneration != generation) {
            return const AccountEndedRoom();
          }
          return PartyScreen(
            api: widget.api,
            code: p.id,
            title: p.title,
            app: _app,
            initialVideoId: videoId,
            initialTitle: title,
            initialPosition: position,
            voiceOn: p.voiceOn,
            chatOn: p.chatOn,
          );
        },
      ),
    );
  }

  void _pick(StreamingApp app) {
    if (_settingsLocked) return;
    if (!app.playsInApp && CompanionApp.forAppId(app.id) == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Rooms on ${app.name} aren’t available yet.')),
      );
      return;
    }
    if (_app == app) return;
    FocusScope.of(context).unfocus();
    _edited();
    setState(() {
      _app = app;
      _videoError = null;
    });
  }

  Widget _actions(
    BuildContext context, {
    required bool stacked,
    required double noticeHeight,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final invite = GlassPillButton(
      label: 'Invite',
      icon: Icons.person_add_alt,
      onPressed: _busy || !_modesSaved ? null : _invite,
    );
    final launch = PrimaryPill(
      label: 'Launch watch room',
      icon: Icons.play_arrow_rounded,
      busy: _busy,
      onPressed: _busy || !_modesSaved ? null : _launch,
    );
    final issue = _videoError ?? _error;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: noticeHeight),
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (issue != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          issue,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.error,
                          ),
                        ),
                      ),
                    if (_restored && _party == null) ...[
                      const HelperText(
                        'Unconfirmed room settings restored. Retry to confirm.',
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          label: const Text('Start fresh'),
                          icon: const Icon(Icons.add),
                          onPressed: _busy ? null : () => setState(_edited),
                        ),
                      ),
                    ],
                    if (_modesSaved)
                      Semantics(
                        liveRegion: true,
                        child: Row(
                          children: [
                            Icon(
                              _settingsLocked
                                  ? Icons.lock
                                  : Icons.lock_outline_rounded,
                              size: 16,
                              color: colors.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _busy
                                    ? 'Creating your room. App, name and modes are locked.'
                                    : _party == null
                                    ? 'Invite locks the app, room name, voice and chat.'
                                    : 'Room settings are saved. You can still choose what to watch.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            if (stacked) ...[
              invite,
              const SizedBox(height: 8),
              launch,
            ] else
              Row(
                children: [
                  invite,
                  const SizedBox(width: 12),
                  Expanded(child: launch),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _heading(String text) => Semantics(
    header: true,
    child: Text(text, style: Theme.of(context).textTheme.titleLarge),
  );

  Widget _servicePicker(double width, double scale) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final compact = width < 218 * scale;
    final columns = width >= 324 * scale
        ? 3
        : width >= 218 * scale
        ? 2
        : 1;
    final cardWidth = (width - 8 * (columns - 1)) / columns;
    Widget choice(StreamingApp app, {bool wide = false}) => _ServiceChoice(
      key: ValueKey(app),
      app: app,
      selected: app == _app,
      wide: wide,
      onPick: _settingsLocked ? null : () => _pick(app),
    );

    final header = Row(
      children: [
        GlassIconButton(
          size: 48,
          icon: Icons.arrow_back_rounded,
          tooltip: 'Back',
          onPressed: () => Navigator.maybePop(context),
        ),
        SizedBox(width: compact ? 6 : 14),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              _showPicker ? 'Start a party' : 'Netflix link',
              style: compact
                  ? theme.textTheme.titleMedium
                  : theme.textTheme.displayMedium,
            ),
          ),
        ),
        if (!_showPicker && !compact)
          const ExcludeSemantics(
            child: AppBadge(StreamingApp.netflix, size: 36),
          ),
      ],
    );
    if (!_showPicker) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: SyncRoom.gutterMd),
          Text(
            'Add a title to launch. Everyone presses Play in Netflix when the countdown ends.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          if (!_settingsLocked)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  setState(() => _showPicker = true);
                },
                icon: const Icon(Icons.swap_horiz_rounded),
                label: const Text('Change app'),
              ),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (!compact) ...[
          const SizedBox(height: 24),
          _heading('Where will you watch?'),
        ],
        const SizedBox(height: 12),
        choice(StreamingApp.youtube, wide: true),
        const SizedBox(height: 18),
        Text('Watch in your own app', style: theme.textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Everyone presses Play when the countdown ends.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final app in StreamingApp.all)
              if (!app.playsInApp)
                SizedBox(
                  width: cardWidth,
                  child: choice(app, wide: columns == 1),
                ),
          ],
        ),
      ],
    );
  }

  Widget _roomDetails(double width, double scale) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final companion = _companion;
    final videoId = companion == null ? youtubeIdFrom(_link.text) : null;
    final externalLabels = width < 268 * scale;
    final linkLabel = companion == null
        ? 'Paste a YouTube link'
        : 'Paste a ${_app.name} link (optional)';
    Widget option(String name, bool value, ValueChanged<bool> change) =>
        SwitchListTile(
          title: Text(name, style: theme.textTheme.bodyLarge),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          value: value,
          onChanged: _settingsLocked
              ? null
              : (value) {
                  _edited();
                  setState(() => change(value));
                },
        );
    final voice = option('Voice call', _voice, (v) => _voice = v);
    final chat = option('Live chat', _chat, (v) => _chat = v);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_showPicker) ...[
          const SizedBox(height: 26),
          _heading('Room details'),
        ],
        const SizedBox(height: 18),
        if (_app == StreamingApp.netflix)
          NetflixTitleEditor(
            controller: _netflix,
            enabled: !_busy,
            nextAfterTime: !_settingsLocked,
          )
        else if (companion != null) ...[
          if (externalLabels) const FieldLabel('What are you watching?'),
          GlassField(
            key: ValueKey('title-${_app.id}'),
            controller: _showTitle,
            enabled: !_busy,
            label: externalLabels ? null : 'What are you watching?',
            hint: externalLabels ? 'Title' : 'e.g. Panchayat S3 E1',
            icon: Icons.movie_outlined,
            textInputAction: TextInputAction.next,
            textCapitalization: TextCapitalization.sentences,
          ),
          const SizedBox(height: 18),
        ],
        if (_app != StreamingApp.netflix) ...[
          if (externalLabels) FieldLabel(linkLabel),
          GlassField(
            key: ValueKey('link-${_app.id}'),
            controller: _link,
            enabled: !_busy,
            label: externalLabels ? null : linkLabel,
            hint: externalLabels
                ? 'Optional'
                : companion?.homeUrl ?? 'youtube.com/watch?v=…',
            icon: Icons.link,
            textInputAction: _settingsLocked
                ? TextInputAction.done
                : TextInputAction.next,
            onChanged: companion == null
                ? (text) => setState(() {
                    if (text.trim().isEmpty || youtubeIdFrom(text) != null) {
                      _videoError = null;
                    }
                  })
                : null,
          ),
        ],
        if (roomInputAssistEnabled && !_settingsLocked && !_restored)
          RoomInputAssist(
            key: ValueKey('assist-${_app.id}'),
            app: _app,
            link: _app == StreamingApp.netflix ? _netflix.linkInput : _link,
            show: _app == StreamingApp.netflix
                ? _netflix.titleInput
                : companion == null
                ? null
                : _showTitle,
            room: _name,
            defaultRoom: _defaultRoom,
            onApply: () {
              if (_app == StreamingApp.netflix) _netflix.refreshSuggestion();
              setState(() {
                _videoError = null;
                if (companion == null) _localVideo = youtubeIdFrom(_link.text);
              });
            },
          ),
        if (companion == null && videoId == null)
          const HelperText('Optional. You can pick a video in the room.'),
        if (videoId != null) ...[
          const SizedBox(height: 12),
          // The thumbnail would contact YouTube while editing a private share.
          if ((_sharedDraft && _party == null) ||
              (roomInputAssistEnabled &&
                  (videoId == _localVideo ||
                      _link.text.trim().contains(RegExp(r'\s')))))
            const HelperText('YouTube video selected.')
          else
            _VideoPreview(videoId: videoId),
        ],
        const SizedBox(height: 18),
        GlassField(
          controller: _name,
          label: 'Room name',
          hint: 'Room name',
          icon: _settingsLocked ? Icons.lock_outline : Icons.chair_outlined,
          textCapitalization: TextCapitalization.sentences,
          enabled: !_settingsLocked,
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        Material(
          color: colors.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: width < 342 * scale
              ? Column(children: [voice, const Divider(height: 1), chat])
              : Row(
                  children: [
                    Expanded(child: voice),
                    Expanded(child: chat),
                  ],
                ),
        ),
        const SizedBox(height: 8),
        const HelperText(
          'Anyone with the room code can join. Share it only with people you trust.',
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    // Scaffold consumes the bottom inset when resizing its body.
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: LayoutBuilder(
              builder: (context, bounds) {
                final width = bounds.maxWidth - 40;
                final stacked = width < 300 * scale;
                // With the keyboard up, let the fields and actions scroll as
                // one unit rather than pinning controls over the active field.
                final inline =
                    keyboardVisible || bounds.maxHeight < (stacked ? 350 : 260);
                final dock = _actions(
                  context,
                  stacked: stacked,
                  noticeHeight: inline
                      ? double.infinity
                      : bounds.maxHeight * .35,
                );
                return Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                12,
                                20,
                                20,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _servicePicker(width, scale),
                                  _roomDetails(width, scale),
                                ],
                              ),
                            ),
                            if (inline) dock,
                          ],
                        ),
                      ),
                    ),
                    if (!inline) dock,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _ServiceChoice extends StatelessWidget {
  const _ServiceChoice({
    super.key,
    required this.app,
    required this.selected,
    required this.wide,
    required this.onPick,
  });

  final StreamingApp app;
  final bool selected;
  final bool wide;
  final VoidCallback? onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150);
    final accent = app.playsInApp ? colors.primary : colors.tertiary;
    final radius = BorderRadius.circular(wide ? 20 : 16);
    final name = Text(
      app.name,
      textAlign: wide ? TextAlign.start : TextAlign.center,
      style: wide ? theme.textTheme.titleMedium : theme.textTheme.labelLarge,
    );
    final badge = app.playsInApp
        ? Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: colors.primary,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(
              Icons.play_arrow_rounded,
              color: colors.onPrimary,
              size: 32,
            ),
          )
        : MediaQuery.withNoTextScaling(child: AppBadge(app, size: 32));
    final mark = AnimatedScale(
      duration: duration,
      scale: selected ? 1 : .85,
      child: Icon(
        selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
        color: selected ? accent : colors.onSurfaceVariant,
        size: 22,
      ),
    );
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      enabled: onPick != null,
      label: app.name,
      hint: app.playsInApp ? 'Plays here' : 'Countdown in your own app',
      onTap: onPick,
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: selected ? accent : colors.outlineVariant,
              width: 1.5,
            ),
            gradient: LinearGradient(
              colors: [
                Color.alphaBlend(
                  accent.withValues(alpha: selected ? .18 : .015),
                  colors.surfaceContainer,
                ),
                colors.surfaceContainer,
              ],
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPick,
              borderRadius: radius,
              focusColor: colors.primary.withValues(alpha: .32),
              child: wide
                  ? Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          badge,
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                name,
                                if (app.playsInApp) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    'Plays here in SyncRoom',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          mark,
                        ],
                      ),
                    )
                  : Stack(
                      alignment: Alignment.topCenter,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 10,
                          ),
                          child: Column(
                            children: [badge, const SizedBox(height: 6), name],
                          ),
                        ),
                        if (selected) Positioned(top: 5, right: 5, child: mark),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VideoPreview extends StatelessWidget {
  const _VideoPreview({required this.videoId});
  final String videoId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return GlassCard(
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
            child: Image.network(
              YoutubePlayerController.getThumbnail(videoId: videoId),
              width: 80,
              height: 48,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 80,
                height: 48,
                color: s.surfaceContainerHigh,
                child: const Icon(Icons.smart_display),
              ),
            ),
          ),
          const SizedBox(width: SyncRoom.gutterMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('YouTube video', style: theme.textTheme.titleMedium),
                Text(
                  'Selected for this room',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: s.secondary,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.check_circle, size: 18, color: s.secondary),
        ],
      ),
    );
  }
}

/// "Invite to watch party": the room code to read out or copy.
class InviteSheet extends StatelessWidget {
  const InviteSheet({
    super.key,
    required this.code,
    this.title,
    this.api,
    this.isCurrent,
  });
  final bool Function()? isCurrent;
  final String code;

  /// Signed-in API: adds "Invite friends" (push) under the link.
  final ApiClient? api;

  /// Room context only. Shared invitations deliberately omit the title.
  final String? title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final api = this.api;
    bool current() =>
        context.mounted &&
        isCurrent?.call() != false &&
        ModalRoute.of(context)?.isCurrent != false;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          SyncRoom.gutterXl,
          0,
          SyncRoom.gutterXl,
          SyncRoom.gutterXl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      'Invite to watch party',
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close invitation',
                  icon: const Icon(Icons.close),
                  onPressed: () {
                    if (current()) Navigator.maybePop(context);
                  },
                ),
              ],
            ),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'Anyone with this link or code can join. Friends can choose '
              'Join with code on Home.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterXl),
            Container(
              padding: const EdgeInsets.symmetric(vertical: SyncRoom.gutterLg),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
                border: Border.all(color: Glass.ring),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  code,
                  textAlign: TextAlign.center,
                  style: SyncRoom.monoSmall(scheme.onSurface)
                      .copyWith(fontSize: 28, height: 1.2, letterSpacing: 6),
                ),
              ),
            ),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              inviteUri(code).toString(),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterLg),
            PrimaryPill(
              icon: Icons.share,
              label: 'Share invite',
              onPressed: () {
                if (!current()) return;
                Navigator.of(context).pop();
                shareInvite(code);
              },
            ),
            const SizedBox(height: SyncRoom.gutterSm),
            Center(
              child: GlassPillButton(
                icon: Icons.content_copy,
                label: 'Copy room code',
                onPressed: () {
                  if (!current()) return;
                  final messenger = ScaffoldMessenger.of(context);
                  Clipboard.setData(ClipboardData(text: code));
                  Navigator.of(context).pop();
                  messenger.showSnackBar(
                    const SnackBar(content: Text('Room code copied')),
                  );
                },
              ),
            ),
            if (api != null) ...[
              const SizedBox(height: SyncRoom.gutterXl),
              InviteFriendsPanel(api: api, code: code, isCurrent: isCurrent),
            ],
          ],
        ),
      ),
    );
  }
}
