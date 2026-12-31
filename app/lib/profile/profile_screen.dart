import 'dart:math' as math;
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../auth/auth_service.dart';
import '../build_config.dart';
import '../sync/drift.dart';
import '../prefs/app_prefs.dart';
import '../push/push_service.dart';
import '../safety/blocked_people_screen.dart';
import '../safety/person_sheet.dart' show confirmSafety;
import '../telemetry/telemetry.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'telemetry_settings.dart';

/// SyncRoom "profile & settings": who you are, how sync behaves, sign out.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.auth, required this.api});
  final AuthService auth;
  final ApiClient api;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } catch (e) {
      _error = accountFeedback(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editName(User user) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _NameDialog(initial: user.displayName ?? ''),
    );
    if (!mounted || name == null || name.isEmpty) return;
    await _run(() async {
      await widget.auth.updateName(name);
      await widget.api.setName(name);
    });
  }

  Future<void> _signOut() async {
    final prefs = PrefsScope.of(context);
    final auth = widget.auth;
    await _run(() async {
      try {
        await auth.signOut();
      } finally {
        // Sign-out can fail after local history was cleared. Keep tracking
        // rooms for the account that Firebase still considers signed in.
        final user = auth.user;
        if (user != null) await prefs.bindAccount(user.uid);
      }
    });
    if (mounted &&
        auth.user == null &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _deleteAccount(User user) async {
    final prefs = PrefsScope.of(context);
    final auth = widget.auth;
    final messenger = ScaffoldMessenger.of(context);
    final ok = await confirmSafety(
      context,
      title: 'Delete your account?',
      body:
          'Your name, friends, blocked people and the rooms you created are '
          'deleted now, and those rooms end for everyone in them. '
          'This can’t be undone.\n\n'
          'Reports about you or by you are kept for a limited time, as the '
          'Privacy Policy explains.'
          '${user.isAnonymous ? '' : '\n\nGoogle will ask you to confirm it’s you.'}',
      action: 'Delete account',
    );
    if (!ok || !mounted) return;
    bool? removed;
    await _run(() async {
      try {
        removed = await auth.deleteAccount(widget.api.deleteAccount);
      } finally {
        final current = auth.user;
        if (current != null) await prefs.bindAccount(current.uid);
      }
    });
    if (removed == null) return;
    if (messenger.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            removed! ? 'Your account is deleted.' : 'Your Yapcorn data is deleted, but the sign-in record couldn’t be removed.',
          ),
        ),
      );
    }
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  void _showBlocked() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => BlockedPeopleScreen(api: widget.api),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final prefs = PrefsScope.of(context);
    return StreamBuilder<User?>(
      stream: widget.auth.userChanges,
      initialData: widget.auth.user,
      builder: (context, snap) {
        final user = snap.data;
        return ProfileView(
          key: ValueKey(user?.uid),
          name: user?.displayName?.trim() ?? '',
          how: user == null
              ? ''
              : user.isAnonymous
              ? 'Guest'
              : (user.email ?? 'Google account'),
          isGuest: user?.isAnonymous ?? false,
          busy: _busy,
          error: _error,
          prefs: prefs,
          onEdit: user == null ? null : () => _editName(user),
          onLinkGoogle: () => _run(widget.auth.signInWithGoogle),
          onSignOut: user == null ? null : _signOut,
          onBlocked: user == null ? null : _showBlocked,
          onDelete: user == null ? null : () => _deleteAccount(user),
          errorColor: scheme.error,
          theme: theme,
        );
      },
    );
  }
}

/// The settings layout from the Figma file, without Firebase, so it can be
/// rendered in tests.
class ProfileView extends StatelessWidget {
  const ProfileView({
    super.key,
    required this.name,
    required this.how,
    required this.isGuest,
    required this.prefs,
    required this.onEdit,
    required this.onLinkGoogle,
    required this.onSignOut,
    required this.theme,
    required this.errorColor,
    this.onBlocked,
    this.onDelete,
    this.busy = false,
    this.error,
  });
  final String name;
  final String how;
  final bool isGuest;
  final AppPrefs prefs;
  final VoidCallback? onEdit;
  final VoidCallback onLinkGoogle;
  final VoidCallback? onSignOut;
  final VoidCallback? onBlocked;
  final VoidCallback? onDelete;
  final ThemeData theme;
  final Color errorColor;
  final bool busy;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    final apps = prefs.linkedApps.length;
    // The list scrolls edge to edge, with its rows at a readable width.
    final side = math.max(
      SyncRoom.pageMargin,
      (MediaQuery.sizeOf(context).width - 640) / 2,
    );
    final roomy =
        MediaQuery.sizeOf(context).width >= 340 &&
        MediaQuery.textScalerOf(context).scale(14) <= 18;
    final edit = GlassPillButton(
      label: 'Edit',
      icon: Icons.edit_rounded,
      onPressed: busy ? null : onEdit,
    );
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackdrop(
        child: Column(
          children: [
            const SafeArea(bottom: false, child: BackTitle('Profile')),
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SyncRoom.pageMargin,
                  ),
                  child: Text(error!, style: TextStyle(color: errorColor)),
                ),
              ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  side,
                  SyncRoom.gutterSm,
                  side,
                  SyncRoom.section + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Row(
                    children: [
                      InitialsAvatar(name: name, size: 76),
                      const SizedBox(width: SyncRoom.gutterLg),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name.isEmpty ? 'No name yet' : name,
                              style: theme.textTheme.headlineMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$how\n$apps ${apps == 1 ? 'app' : 'apps'} saved',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (roomy) ...[
                        const SizedBox(width: SyncRoom.gutterSm),
                        edit,
                      ],
                    ],
                  ),
                  if (!roomy) ...[
                    const SizedBox(height: SyncRoom.gutterMd),
                    edit,
                  ],
                  if (isGuest && AuthService.googleAvailable) ...[
                    const SizedBox(height: SyncRoom.gutterLg),
                    FilledButton.icon(
                      icon: const Icon(Icons.link_rounded),
                      label: const Text('Link Google'),
                      onPressed: busy ? null : onLinkGoogle,
                    ),
                  ],
                  if (isGuest) ...[
                    const SizedBox(height: 12),
                    Text(
                      !AuthService.googleAvailable
                          ? 'This beta uses guest accounts. Save your room links before signing out or switching devices.'
                          : 'Link Google to keep your account when you switch devices. Recent rooms stay on this phone. Save your room links before switching.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('Watch party defaults'),
                  GroupCard(
                    indent: 70,
                    children: [
                      ToggleRow(
                        icon: Icons.mic_off_rounded,
                        title: 'Join rooms muted',
                        subtitle: 'Keep your mic off until you tap unmute',
                        value: prefs.joinMuted,
                        onChanged: prefs.setJoinMuted,
                      ),
                      const ListRow(
                        leading: IconTile(Icons.sync_rounded),
                        title: 'Automatic sync',
                        subtitle:
                            'Playback catches up automatically when it drifts by more than ${DriftPolicy.defaultSeekThreshold}s.',
                      ),
                    ],
                  ),
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('Notifications'),
                  if (androidBeta)
                    const GroupCard(
                      children: [
                        ListRow(
                          leading: IconTile(Icons.notifications_off_rounded),
                          title: 'Invite notifications are off in this beta',
                          subtitle: 'Use a room link or code to join.',
                        ),
                      ],
                    )
                  else
                    const _NotificationSettings(),
                  if (TelemetryScope.maybeOf(context)
                      case final telemetry?) ...[
                    const SizedBox(height: SyncRoom.section),
                    if (telemetry.needsRetry)
                      Semantics(
                        liveRegion: true,
                        child: Column(
                          children: [
                            const Text(
                              'Couldn’t confirm sharing is off. Previous settings may return after restart.',
                            ),
                            TextButton(
                              onPressed: () => telemetry.change(
                                analytics: false,
                                diagnostics: false,
                              ),
                              child: const Text('Retry turning off sharing'),
                            ),
                          ],
                        ),
                      )
                    else
                      TelemetrySettings(
                        analytics: telemetry.analytics,
                        diagnostics: telemetry.diagnosticsAvailable
                            ? telemetry.diagnostics
                            : null,
                        onChanged: telemetry.change,
                      ),
                  ],
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('Privacy and safety'),
                  GroupCard(
                    children: [
                      ListRow(
                        leading: const IconTile(Icons.block_rounded),
                        title: 'Blocked people',
                        trailing: Icon(
                          Icons.chevron_right_rounded,
                          color: scheme.onSurfaceVariant,
                        ),
                        onTap: busy ? null : onBlocked,
                      ),
                    ],
                  ),
                  const SizedBox(height: SyncRoom.section),
                  GroupCard(
                    children: [
                      ListRow(
                        leading: const IconTile(Icons.logout_rounded),
                        title: 'Sign out',
                        onTap: busy ? null : onSignOut,
                      ),
                    ],
                  ),
                  const SizedBox(height: SyncRoom.gutterMd),
                  DangerButton(
                    label: 'Delete account',
                    onPressed: busy ? null : onDelete,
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

/// Reads OS permission only; registration and delivery are separate checks.
class _NotificationSettings extends StatefulWidget {
  const _NotificationSettings();

  @override
  State<_NotificationSettings> createState() => _NotificationSettingsState();
}

class _NotificationSettingsState extends State<_NotificationSettings>
    with WidgetsBindingObserver {
  PushService? _push;
  AuthorizationStatus? _status;
  bool _initialized = false;
  bool _checking = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final push = context.dependOnInheritedWidgetOfExactType<PushScope>()?.push;
    if (!_initialized || push != _push) {
      _initialized = true;
      _push = push;
      unawaited(_refresh());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final request = ++_request;
    final push = _push;
    setState(() {
      _status = null;
      _checking = push != null;
    });
    if (push == null) return;
    AuthorizationStatus? status;
    try {
      status = await push.messaging.getAuthorizationStatus().timeout(
        push.registrationLookupTimeout,
      );
    } catch (_) {
      // Missing platform support and unavailable reads keep the fallback open.
    }
    if (!mounted || request != _request) return;
    setState(() {
      _status = status;
      _checking = false;
    });
  }

  @override
  void dispose() {
    _request++;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  String get _label {
    if (_checking) return 'Checking notification permission…';
    return switch (_status) {
      AuthorizationStatus.authorized => 'Allowed on this phone',
      AuthorizationStatus.provisional => 'Allowed quietly on this phone',
      AuthorizationStatus.denied ||
      AuthorizationStatus.deniedPermanently => 'Not allowed on this phone',
      AuthorizationStatus.notDetermined => 'Permission not decided',
      null => 'Notification status unavailable',
    };
  }

  Future<void> _settingsHelp() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Notification settings'),
      scrollable: true,
      content: Text(
        defaultTargetPlatform == TargetPlatform.android
            ? 'Open your phone’s Settings → Apps → Yapcorn → Notifications. '
                  'Your phone may call this App notifications. '
                  'Return here to refresh the permission status.'
            : 'Open Settings → Notifications → Yapcorn to change permission. '
                  'Return here to refresh the permission status.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasSettingsPath =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const IconTile(Icons.notifications_rounded),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Room invites', style: theme.textTheme.titleMedium),
                const SizedBox(height: 2),
                Semantics(
                  liveRegion: true,
                  child: Text(_label, style: theme.textTheme.bodySmall),
                ),
                const SizedBox(height: SyncRoom.gutterSm),
                Text(
                  'Permission does not confirm delivery of an invite. '
                  'Invite codes and links still work.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (hasSettingsPath || _push != null)
                  Wrap(
                    children: [
                      if (hasSettingsPath)
                        _TextLink('Notification settings', _settingsHelp),
                      if (_push != null)
                        _TextLink(
                          'Refresh status',
                          _checking ? null : _refresh,
                        ),
                    ],
                  )
                else
                  const SizedBox(height: 6),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A text button whose words, not its padding, line up with the text above.
class _TextLink extends StatelessWidget {
  const _TextLink(this.label, this.onPressed);
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      padding: const EdgeInsetsDirectional.only(end: 20),
      textStyle: Theme.of(context).textTheme.titleSmall,
    ),
    onPressed: onPressed,
    child: Text(label),
  );
}

/// Owns its text controller, so it lives exactly as long as the dialog.
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.initial});
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  bool _missing = false;

  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;

  void _save() {
    if (!_current) return;
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _missing = true);
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      // In landscape a keyboard can leave less height than the action row.
      // Let actions scroll with the field so they never cover the input.
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SyncRoom.gutterXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Leave the field in view above a landscape keyboard.
            if (MediaQuery.sizeOf(context).height -
                    MediaQuery.viewInsetsOf(context).bottom >=
                240) ...[
              ExcludeSemantics(
                child: Text(
                  'Your name',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: SyncRoom.gutterMd),
            ],
            Semantics(
              label: 'Your name',
              child: TextField(
                controller: _controller,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                maxLength: 40,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                onChanged: (value) {
                  if (_missing && _current && value.trim().isNotEmpty) {
                    setState(() => _missing = false);
                  }
                },
                decoration: InputDecoration(
                  fillColor: Theme.of(context).colorScheme.surfaceContainerHigh,
                  hintText: 'Name your crew sees',
                  errorText: _missing ? 'Enter a name' : null,
                  errorMaxLines: 2,
                ),
              ),
            ),
            const SizedBox(height: SyncRoom.gutterLg),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: SyncRoom.gutterSm,
              runSpacing: SyncRoom.gutterSm,
              children: [
                TextButton(
                  onPressed: () {
                    if (_current) Navigator.of(context).pop();
                  },
                  child: const Text('Cancel'),
                ),
                FilledButton(onPressed: _save, child: const Text('Save')),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
