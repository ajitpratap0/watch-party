import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../files/file_field.dart';
import '../files/file_player.dart';
import '../files/local_video.dart';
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
  bool _allApps = false;
  final _showTitles = <StreamingApp, TextEditingController>{};
  TextEditingController get _showTitle =>
      _showTitles.putIfAbsent(_app, TextEditingController.new);
  LocalVideo? _file;
  late final TextEditingController _name;

  /// A live match on a companion app: no countdown, and chat waits for the
  /// slower screens.
  bool _liveMatch = false;
  bool get _live => _liveMatch && _companion != null && !_isNetflix;
  bool get _isNetflix => _app == StreamingApp.netflix;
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
      text: first.isEmpty
          ? appText.commonWatchParty
          : appText.createNameSWatchParty(first),
    );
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
      _name.text.trim().isEmpty ? appText.commonWatchParty : _name.text.trim();

  /// The room is created on first need (Invite or Launch), once.
  Future<PartyInfo?> _ensureParty() async {
    if (_busy) return null;
    if (_app.playsInApp &&
        _link.text.trim().isNotEmpty &&
        youtubeIdFrom(_link.text) == null) {
      setState(() {
        _videoError = appText.createEnterAValidYoutubeLink;
      });
      return null;
    }
    final prefs = PrefsScope.of(context);
    final pending = prefs.pendingCreation;
    if (!prefs.roomsAllowed || _accountGeneration != pending.generation) {
      setState(() => _error = appText.createYourAccountChangedGoBack);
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
          _error = appText.createThisServerDidNotSave;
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
          _error =
              _app == StreamingApp.file && e is ApiException && e.status == 400
              ? appText.createWatchingYourOwnVideoIsnt
              : e is ApiTimeoutException
              ? appText.createCouldntConfirmTheRoomRetry
              : appText.createCouldntOpenARoomTry;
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
    final file = _file;
    if (_app == StreamingApp.file) {
      final name = _showTitle.text.trim();
      if (file == null || name.isEmpty) {
        setState(
          () => _videoError = file == null
              ? appText.createChooseTheVideoYouWant
              : appText.createAddANameForThe,
        );
        return;
      }
      videoId = file.mediaId(DateTime.now().millisecondsSinceEpoch);
      OpenedVideos.remember(videoId, file);
      title = name.length > maxTitleLength
          ? name.substring(0, maxTitleLength)
          : name;
    } else if (_app == StreamingApp.netflix) {
      final selection = _netflix.validate();
      if (selection == null) return;
      videoId = selection.mediaId;
      title = selection.title;
      position = selection.position;
    } else if (companion != null) {
      final showTitle = _showTitle.text.trim();
      if (showTitle.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _live
                  ? appText.createAddTheMatchYoureWatching
                  : appText.createAddWhatYoureWatchingOn(_app.name),
            ),
          ),
        );
        return;
      }
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      videoId = _live
          ? companion.liveIdFor(nowMs: nowMs)
          : companion.mediaIdFor(link: _link.text, nowMs: nowMs);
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
    if (!app.playsInApp &&
        app != StreamingApp.file &&
        CompanionApp.forAppId(app.id) == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(appText.createRoomsOnAppArentAvailable(app.name)),
        ),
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

  /// The two ways forward, and anything that went wrong on the way.
  Widget _actions(
    BuildContext context, {
    required bool stacked,
    required bool narrow,
    required double noticeHeight,
    Color? color,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final onInvite = _busy || !_modesSaved ? null : _invite;
    final invite = narrow && !stacked
        ? GlassIconButton(
            icon: Icons.person_add_alt_rounded,
            tooltip: context.text.createInvite,
            size: 52,
            onPressed: onInvite,
          )
        : GlassPillButton(
            label: context.text.createInvite,
            icon: Icons.person_add_alt_rounded,
            onPressed: onInvite,
          );
    final launch = PrimaryPill(
      label: context.text.createLaunchWatchRoom,
      icon: Icons.play_arrow_rounded,
      busy: _busy,
      onPressed: _busy || !_modesSaved ? null : _launch,
    );
    final issue = _videoError ?? _error;
    final notices = [
      if (issue != null)
        Semantics(
          liveRegion: true,
          child: Text(
            issue,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
          ),
        ),
      if (_restored && _party == null) ...[
        HelperText(context.text.createUnconfirmedRoomSettingsRestoredRetry),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: _busy ? null : () => setState(_edited),
            icon: const Icon(Icons.add_rounded),
            label: Text(context.text.createStartFresh),
          ),
        ),
      ],
      if (_modesSaved && _settingsLocked)
        Semantics(
          liveRegion: true,
          child: Text(
            _busy
                ? context.text.createCreatingYourRoomAppName
                : context.text.createRoomSettingsAreSavedYou,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
    ];
    return DecoratedBox(
      decoration: BoxDecoration(color: color ?? SyncRoom.bar(colors)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          12 + MediaQuery.paddingOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (notices.isNotEmpty) ...[
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: noticeHeight),
                child: SingleChildScrollView(
                  primary: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: notices,
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            if (stacked) ...[
              launch,
              const SizedBox(height: 8),
              invite,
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
    // However many services a country has, tiles keep a readable width.
    final columns = ((width + 10) / (108 * scale + 10)).floor().clamp(1, 6);
    final cardWidth = (width - 10 * (columns - 1)) / columns;
    Widget choice(StreamingApp app, {bool wide = false}) => _ServiceChoice(
      key: ValueKey(app),
      app: app,
      selected: app == _app,
      wide: wide,
      onPick: _settingsLocked ? null : () => _pick(app),
    );

    final prefs = PrefsScope.of(context);
    final all = prefs.region.allApps;
    final offersFile = FileAccessScope.of(context).picker.supported;
    final shown = _allApps
        ? all
        : [
            ...prefs.suggestedApps,
            // A restored or pre-selected app must stay visible. Your own
            // video has its own choice above the list.
            if (!prefs.suggestedApps.contains(_app) &&
                !(offersFile && _app == StreamingApp.file))
              _app,
          ];
    if (!_showPicker) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            appText.createAddATitleToLaunch,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          if (!_settingsLocked)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  setState(() => _showPicker = true);
                },
                icon: const Icon(Icons.swap_horiz_rounded),
                label: Text(appText.createChangeApp),
              ),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(appText.createWhereWillYouWatch),
        const SizedBox(height: 12),
        choice(StreamingApp.youtube, wide: true),
        if (offersFile) ...[
          const SizedBox(height: 10),
          choice(StreamingApp.file, wide: true),
        ],
        const SizedBox(height: 18),
        Text(
          appText.createWatchInYourOwnApp,
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 2),
        Text(
          appText.createEveryonePressesPlayWhenThe,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final app in shown)
              if (!app.playsInApp)
                SizedBox(
                  width: cardWidth,
                  child: choice(app, wide: columns == 1),
                ),
          ],
        ),
        if (!_settingsLocked && shown.length < all.length) ...[
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => setState(() => _allApps = true),
              icon: const Icon(Icons.expand_more_rounded),
              label: Text(appText.createMoreApps),
            ),
          ),
        ],
      ],
    );
  }

  Widget _roomDetails() {
    final theme = Theme.of(context);
    final companion = _companion;
    final file = _app == StreamingApp.file;
    final youtube = _app == StreamingApp.youtube;
    final videoId = youtube ? youtubeIdFrom(_link.text) : null;
    const gap = SizedBox(height: 18);
    ValueChanged<bool>? change(ValueChanged<bool> set) => _settingsLocked
        ? null
        : (value) {
            _edited();
            setState(() => set(value));
          };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_showPicker) ...[_heading(appText.createRoomDetails), gap],
        if (file)
          FileField(
            video: _file,
            title: _showTitle,
            enabled: !_busy,
            onChosen: (video) => setState(() {
              _file = video;
              _videoError = null;
            }),
            onTitle: () => setState(() => _videoError = null),
          )
        else if (_app == StreamingApp.netflix)
          NetflixTitleEditor(
            controller: _netflix,
            enabled: !_busy,
            nextAfterLink: !_settingsLocked,
          )
        else if (companion != null) ...[
          GroupCard(
            children: [
              ToggleRow(
                icon: Icons.sports_cricket_rounded,
                title: appText.commonLiveMatch,
                subtitle: appText.createChatWaitsForSlowerScreens,
                value: _liveMatch,
                onChanged: _busy
                    ? null
                    : (on) => setState(() => _liveMatch = on),
              ),
            ],
          ),
          gap,
          GlassField(
            key: ValueKey('title-${_app.id}'),
            controller: _showTitle,
            enabled: !_busy,
            label: _live
                ? appText.createWhichMatch
                : appText.commonWhatAreYouWatching,
            hint: _live
                ? appText.createEGMumbaiVChennai
                : appText.createEGPanchayatS3E1,
            icon: _live ? Icons.stadium_outlined : Icons.movie_outlined,
            textInputAction: TextInputAction.next,
            textCapitalization: TextCapitalization.sentences,
          ),
          if (!_live) gap,
        ],
        if (!_isNetflix && !_live && !file)
          GlassField(
            key: ValueKey('link-${_app.id}'),
            controller: _link,
            enabled: !_busy,
            label: companion == null
                ? appText.createYoutubeLinkOptional
                : appText.createAppLinkOptional(_app.name),
            hint: companion?.homeUrl ?? 'youtube.com/watch?v=…',
            icon: Icons.link_rounded,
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
        if (youtube && videoId == null)
          HelperText(appText.createYouCanAlsoPickA),
        if (videoId != null) ...[
          const SizedBox(height: 12),
          // The thumbnail would contact YouTube while editing a private share.
          if (_sharedDraft && _party == null)
            HelperText(appText.createYoutubeVideoSelected)
          else
            _VideoPreview(videoId: videoId),
        ],
        gap,
        GlassField(
          controller: _name,
          label: appText.createRoomName,
          hint: appText.createRoomName,
          icon: _settingsLocked
              ? Icons.lock_outline_rounded
              : Icons.chair_outlined,
          textCapitalization: TextCapitalization.sentences,
          enabled: !_settingsLocked,
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 24),
        GroupCard(
          indent: 70,
          children: [
            ToggleRow(
              icon: Icons.mic_none_rounded,
              title: appText.createVoiceCall,
              subtitle: appText.createTalkWhileYouWatch,
              value: _voice,
              onChanged: change((v) => _voice = v),
            ),
            ToggleRow(
              icon: Icons.chat_bubble_outline_rounded,
              title: appText.createLiveChat,
              subtitle: appText.createMessagesAndReactions,
              value: _chat,
              onChanged: change((v) => _chat = v),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              _settingsLocked ? Icons.lock : Icons.lock_outline_rounded,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _party == null
                    ? context.text.createCodeNoteLocks
                    : context.text.createCodeNote,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    // Scaffold consumes the bottom inset when resizing its body.
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final header = BackTitle(
      _showPicker
          ? context.text.createStartAParty
          : context.text.createNetflixLink,
      trailing: _showPicker
          ? null
          : const ExcludeSemantics(
              child: AppBadge(StreamingApp.netflix, size: 36),
            ),
    );
    return Scaffold(
      body: AmbientBackdrop(
        child: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, screen) {
              final split =
                  _showPicker && Layout.twoPane(screen.maxWidth, context);
              final pane = split
                  ? math.min(screen.maxWidth, 1080) / 2
                  : math.min(screen.maxWidth, 640).toDouble();
              final width = pane - 40;
              // Only the launch button must keep its words on a small phone.
              final narrow = width < 310 * scale;
              final stacked = width < 262 * scale;

              // The last pane holds the fields and the buttons that use them.
              Widget form(List<Widget> children) => LayoutBuilder(
                builder: (context, bounds) {
                  // With the keyboard up, let the fields and actions scroll as
                  // one unit rather than pinning controls over the active one.
                  final inline =
                      keyboardVisible ||
                      bounds.maxHeight < (stacked ? 350 : 260);
                  final dock = _actions(
                    context,
                    stacked: stacked,
                    narrow: narrow,
                    // Beside the picker the page itself is the surface.
                    color: split ? Colors.transparent : null,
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
                                  8,
                                  20,
                                  24,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: children,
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
              );

              return Center(
                child: SizedBox(
                  width: split ? pane * 2 : pane,
                  child: Column(
                    children: [
                      header,
                      Expanded(
                        child: split
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: SingleChildScrollView(
                                      primary: false,
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        8,
                                        20,
                                        24,
                                      ),
                                      child: _servicePicker(width, scale),
                                    ),
                                  ),
                                  Expanded(child: form([_roomDetails()])),
                                ],
                              )
                            : form([
                                _servicePicker(width, scale),
                                SizedBox(height: _showPicker ? 28 : 18),
                                _roomDetails(),
                              ]),
                      ),
                    ],
                  ),
                ),
              );
            },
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
    final radius = BorderRadius.circular(wide ? 22 : 20);
    final badge = MediaQuery.withNoTextScaling(
      child: AppBadge(app, size: wide ? 44 : 36),
    );
    final mark = Icon(
      selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
      color: selected ? colors.primary : colors.onSurfaceVariant,
      size: wide ? 22 : 18,
    );
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      enabled: onPick != null,
      label: app.name,
      hint: app.playsInApp
          ? context.text.createPlaysHere
          : app == StreamingApp.file
          ? app.blurb
          : context.text.createCountdownInYourOwnApp,
      onTap: onPick,
      child: ExcludeSemantics(
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          foregroundDecoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: selected ? colors.primary : Colors.transparent,
              width: 2,
            ),
          ),
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected
                ? Color.alphaBlend(
                    colors.primary.withValues(alpha: .14),
                    colors.surfaceContainer,
                  )
                : Glass.fill(colors),
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPick,
              borderRadius: radius,
              focusColor: colors.primary.withValues(alpha: .32),
              child: wide
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          badge,
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  app.name,
                                  style: theme.textTheme.titleMedium,
                                ),
                                if (app.playsInApp ||
                                    app == StreamingApp.file) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    app.playsInApp
                                        ? context.text.commonPlaysHereInYapcorn
                                        : app.blurb,
                                    style: theme.textTheme.bodySmall?.copyWith(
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
                      alignment: Alignment.center,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 14,
                          ),
                          child: Center(
                            heightFactor: 1,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                badge,
                                const SizedBox(height: 8),
                                Text(
                                  app.name,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.labelMedium,
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (selected)
                          PositionedDirectional(top: 6, end: 6, child: mark),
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
                Text(
                  context.text.createYoutubeVideo,
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  context.text.createSelectedForThisRoom,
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
    void copy() {
      if (!current()) return;
      final messenger = ScaffoldMessenger.of(context);
      Clipboard.setData(ClipboardData(text: code));
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(content: Text(context.text.createRoomCodeCopied)),
      );
    }

    return SheetBody(
      children: [
        SheetHeader(
          context.text.createInviteToWatchParty,
          note: context.text.createAnyoneWithThisLinkOr,
          onClose: () {
            if (current()) Navigator.maybePop(context);
          },
        ),
        const SizedBox(height: 18),
        Material(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            button: true,
            label: context.text.createCopyRoomCode,
            value: code,
            onTap: copy,
            excludeSemantics: true,
            child: InkWell(
              onTap: copy,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              code,
                              style: SyncRoom.monoSmall(scheme.onSurface)
                                  .copyWith(
                                    fontSize: 24,
                                    height: 1.3,
                                    letterSpacing: 4,
                                  ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            inviteUri(code).toString(),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Icon(
                      Icons.content_copy_rounded,
                      size: 22,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        PrimaryPill(
          icon: Icons.share_rounded,
          label: context.text.createShareInvite,
          onPressed: () {
            if (!current()) return;
            Navigator.of(context).pop();
            shareInvite(code);
          },
        ),
        if (api != null) ...[
          const SizedBox(height: 24),
          InviteFriendsPanel(api: api, code: code, isCurrent: isCurrent),
        ],
      ],
    );
  }
}
