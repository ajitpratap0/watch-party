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
import 'party_screen.dart';

/// The YouTube video id in a link or a bare id, or null.
String? youtubeIdFrom(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  final id = YoutubePlayerController.convertUrlToId(t) ?? t;
  return RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) ? id : null;
}

/// Figma "Create room & pick app": pick the app, paste what to watch,
/// name the room, choose voice and chat, invite, launch.
class CreatePartyScreen extends StatefulWidget {
  const CreatePartyScreen({super.key, required this.api, this.userName});
  final ApiClient api;

  /// For the default room name ("Kabir's watch party").
  final String? userName;

  @override
  State<CreatePartyScreen> createState() => _CreatePartyScreenState();
}

class _CreatePartyScreenState extends State<CreatePartyScreen> {
  StreamingApp _app = StreamingApp.youtube;
  final _link = TextEditingController();

  /// Companion mode: what everyone plays in their own app.
  final _showTitle = TextEditingController();
  late final TextEditingController _name;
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
    final first = widget.userName?.trim().split(' ').first ?? '';
    _name = TextEditingController(
      text: first.isEmpty ? 'Watch party' : '$first’s watch party',
    );
    _name.addListener(_titleEdited);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_accountGeneration != null) return;
    final pending = PrefsScope.of(context).pendingCreation;
    _accountGeneration = pending.generation;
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
    _link.dispose();
    _showTitle.dispose();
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
      if (pending.account != null) {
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
      if (pending.account != null && !pending.isCurrent(generation, key)) {
        return null;
      }
      await pending.clear(key: key);
      if (!current()) return null;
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
    final p = await _ensureParty();
    if (p == null ||
        !mounted ||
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
    final companion = _companion;
    final link = _link.text;
    final showTitle = _showTitle.text.trim();
    if (companion != null && showTitle.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Add what you’re watching on ${_app.name}.')),
      );
      return;
    }
    final p = await _ensureParty();
    if (p == null ||
        !mounted ||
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
            initialVideoId: companion == null
                ? youtubeIdFrom(link)
                : companion.mediaIdFor(
                    link: link,
                    nowMs: DateTime.now().millisecondsSinceEpoch,
                  ),
            initialTitle: companion == null
                ? null
                : showTitle.substring(
                    0,
                    showTitle.length > maxTitleLength
                        ? maxTitleLength
                        : showTitle.length,
                  ),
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
    _edited();
    setState(() {
      _app = app;
      _videoError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final companion = _companion;
    final videoId = companion == null ? youtubeIdFrom(_link.text) : null;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackdrop(
        child: Column(
          children: [
            GlassHeader(
              leading: const BackTitle('Start watch party'),
              trailing: StatusPill(
                _party == null
                    ? 'NEW ROOM'
                    : !_modesSaved
                    ? 'ROOM NOT READY'
                    : 'ROOM #${_party!.id}',
                tone: PillTone.mint,
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(SyncRoom.pageMargin),
                children: [
                  SectionHeader(
                    '1. Pick your app',
                    trailing: Text(
                      _app.name,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: s.primary,
                      ),
                    ),
                  ),
                  const HelperText(
                    'YouTube plays here. For other services, press Play '
                    'in your own app when the countdown ends.',
                  ),
                  const SizedBox(height: SyncRoom.gutterMd),
                  _AppGrid(
                    selected: _app,
                    onPick: _settingsLocked ? null : _pick,
                  ),
                  if (!_settingsLocked)
                    const HelperText(
                      'Invite locks the service, room name, voice and chat settings.',
                    )
                  else
                    HelperText(
                      _busy
                          ? 'Creating your room. App, name and modes are locked.'
                          : !_modesSaved
                          ? 'This room could not save your settings. '
                                'Go back to start a new room.'
                          : 'Room settings are saved. App, name and modes are '
                                'locked. You can still choose what to watch.',
                    ),
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('2. Choose show or paste link'),
                  if (companion != null) ...[
                    const FieldLabel('What are you watching?'),
                    GlassField(
                      controller: _showTitle,
                      enabled: !_busy,
                      hint: 'e.g. Panchayat S3 E1',
                      icon: Icons.movie,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: (_) => setState(() {}),
                    ),
                    const SizedBox(height: SyncRoom.gutterSm),
                    FieldLabel('Paste a ${_app.name} link (optional)'),
                    GlassField(
                      controller: _link,
                      enabled: !_busy,
                      hint: companion.homeUrl,
                      icon: Icons.link,
                      onChanged: (_) => setState(() {}),
                    ),
                    HelperText(
                      'Everyone plays it in their own ${_app.name} app. '
                      'SyncRoom counts you in 3-2-1 and keeps the clock.',
                    ),
                  ] else ...[
                    const FieldLabel('Paste a YouTube link'),
                    GlassField(
                      controller: _link,
                      enabled: !_busy,
                      hint: 'youtube.com/watch?v=…',
                      icon: Icons.link,
                      onChanged: (text) => setState(() {
                        if (text.trim().isEmpty ||
                            youtubeIdFrom(text) != null) {
                          _videoError = null;
                        }
                      }),
                    ),
                    const HelperText(
                      'Optional: you can also paste one once the room is open.',
                    ),
                  ],
                  if (videoId != null) ...[
                    const SizedBox(height: SyncRoom.gutterMd),
                    _VideoPreview(videoId: videoId),
                  ],
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('3. Watch together mode'),
                  const FieldLabel('Room name'),
                  GlassField(
                    controller: _name,
                    hint: 'Room name',
                    textCapitalization: TextCapitalization.sentences,
                    enabled: !_settingsLocked,
                    onChanged: (_) => setState(() {}),
                  ),
                  const HelperText('Anyone with the room code can join'),
                  const SizedBox(height: SyncRoom.gutterMd),
                  Row(
                    children: [
                      Expanded(
                        child: _ModeTile(
                          icon: Icons.mic,
                          label: 'Voice call',
                          on: _voice,
                          onTap: _settingsLocked
                              ? null
                              : () {
                                  _edited();
                                  setState(() => _voice = !_voice);
                                },
                        ),
                      ),
                      const SizedBox(width: SyncRoom.gutterSm),
                      const Expanded(
                        child: _ModeTile(
                          icon: Icons.videocam_off,
                          label: 'Video bubbles',
                          caption: 'Soon',
                          on: false,
                        ),
                      ),
                      const SizedBox(width: SyncRoom.gutterSm),
                      Expanded(
                        child: _ModeTile(
                          icon: Icons.chat_bubble,
                          label: 'Live chat',
                          on: _chat,
                          onTap: _settingsLocked
                              ? null
                              : () {
                                  _edited();
                                  setState(() => _chat = !_chat);
                                },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('4. Invite crew'),
                  Text(
                    _party == null
                        ? 'Tap Invite for a link to share. Friends can also '
                              'enter the room code under Jump in.'
                        : !_modesSaved
                        ? 'Invites are unavailable until the server saves '
                              'your room settings.'
                        : 'Share the invite link, or code ${_party!.id} for '
                              'Jump in.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: s.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: SyncRoom.gutterXl),
                ],
              ),
            ),
            GlassDock(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_restored && _party == null) ...[
                    const HelperText(
                      'Unconfirmed room settings restored. Retry to confirm.',
                    ),
                    GlassPillButton(
                      label: 'Start fresh',
                      icon: Icons.add,
                      onPressed: _busy ? null : () => setState(_edited),
                    ),
                  ],
                  if (_error != null) HelperText(_error!, color: s.error),
                  if (_videoError != null)
                    Semantics(
                      liveRegion: true,
                      child: HelperText(_videoError!, color: s.error),
                    ),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final invite = GlassPillButton(
                        label: 'Invite',
                        icon: Icons.share,
                        onPressed: _busy || !_modesSaved ? null : _invite,
                      );
                      final launch = PrimaryPill(
                        label: 'Launch watch room',
                        icon: Icons.play_arrow,
                        busy: _busy,
                        onPressed: _busy || !_modesSaved ? null : _launch,
                      );
                      final labelSize = MediaQuery.textScalerOf(context)
                          .scale(14);
                      if (constraints.maxWidth < 18 * labelSize) {
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [invite, const SizedBox(height: 4), launch],
                        );
                      }
                      return Row(
                        children: [
                          invite,
                          const SizedBox(width: 4),
                          Expanded(child: launch),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppGrid extends StatelessWidget {
  const _AppGrid({required this.selected, required this.onPick});
  final StreamingApp selected;
  final ValueChanged<StreamingApp>? onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: SyncRoom.gutterMd,
      crossAxisSpacing: SyncRoom.gutterSm,
      // The badge and single-line name need the same height on narrow phones.
      mainAxisExtent:
          2 * SyncRoom.gutterMd +
          32 +
          SyncRoom.gutterSm +
          MediaQuery.textScalerOf(context).scale(18),
      children: [
        for (final app in StreamingApp.all)
          Semantics(
            container: true,
            button: true,
            selected: app == selected,
            inMutuallyExclusiveGroup: true,
            enabled: onPick != null,
            label: app.name,
            hint: app.playsInApp ? 'Plays here' : 'Countdown in your own app',
            onTap: onPick == null ? null : () => onPick!(app),
            child: ExcludeSemantics(
              child: GlassCard(
                radius: SyncRoom.radiusXl,
                onTap: onPick == null ? null : () => onPick!(app),
                color: app == selected
                    ? s.primary.withValues(alpha: 0.10)
                    : null,
                borderColor: app == selected
                    ? s.primary.withValues(alpha: 0.65)
                    : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        AppBadge(app, size: 32),
                        const Spacer(),
                        if (app == selected)
                          Icon(Icons.check_circle, size: 16, color: s.primary)
                        else if (!app.playsInApp &&
                            CompanionApp.forAppId(app.id) == null)
                          Text(
                            'SOON',
                            style: SyncRoom.monoSmall(s.onSurfaceVariant)
                                .copyWith(fontSize: 10),
                          ),
                      ],
                    ),
                    Text(
                      app.shortName ?? app.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color:
                            app.playsInApp ||
                                CompanionApp.forAppId(app.id) != null
                            ? s.onSurface
                            : s.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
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
                  'Ready to sync • plays for everyone',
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

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    required this.icon,
    required this.label,
    required this.on,
    this.onTap,
    this.caption,
  });
  final IconData icon;
  final String label;
  final bool on;
  final VoidCallback? onTap;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Semantics(
      toggled: on,
      enabled: onTap != null,
      child: GlassCard(
        radius: SyncRoom.radiusXl,
        onTap: onTap,
        color: on ? s.primary.withValues(alpha: 0.10) : null,
        borderColor: on ? s.primary.withValues(alpha: 0.7) : null,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        child: Column(
          children: [
            Icon(icon, size: 18, color: on ? s.primary : s.onSurfaceVariant),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: onTap == null ? s.onSurfaceVariant : s.onSurface,
              ),
            ),
            if (caption != null)
              Text(
                caption!.toUpperCase(),
                style: SyncRoom.monoSmall(s.outline).copyWith(fontSize: 10),
              ),
          ],
        ),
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

  /// The room's name, for the share message.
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
            Text('Invite to watch party', style: theme.textTheme.titleLarge),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'Share the link: it opens the room in SyncRoom. Or friends tap '
              'Jump in on their home screen and enter this code.',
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
              child: Text(
                code,
                textAlign: TextAlign.center,
                style: SyncRoom.monoSmall(scheme.onSurface)
                    .copyWith(fontSize: 28, height: 1.2, letterSpacing: 6),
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
