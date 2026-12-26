import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../auth/auth_service.dart';
import '../sync/drift.dart';
import '../prefs/app_prefs.dart';
import '../push/push_service.dart';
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
  final ThemeData theme;
  final Color errorColor;
  final bool busy;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    final apps = prefs.linkedApps.length;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackdrop(
        child: Column(
          children: [
            const GlassHeader(leading: BackTitle('Profile & settings')),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  SyncRoom.pageMargin,
                  SyncRoom.gutterLg,
                  SyncRoom.pageMargin,
                  SyncRoom.section,
                ),
                children: [
                  if (busy) const LinearProgressIndicator(),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
                      child: Text(error!, style: TextStyle(color: errorColor)),
                    ),
                  GlassCard(
                    padding: const EdgeInsets.all(SyncRoom.gutterLg),
                    child: Row(
                      children: [
                        InitialsAvatar(
                          name: name,
                          size: 60,
                          ring: scheme.primary,
                        ),
                        const SizedBox(width: SyncRoom.gutterLg),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name.isEmpty ? 'No name yet' : name,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleLarge,
                              ),
                              Text(
                                '$how • $apps ${apps == 1 ? 'app' : 'apps'} saved',
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        GlassPillButton(
                          dense: true,
                          label: 'Edit',
                          onPressed: onEdit,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('Watch party defaults'),
                  _ToggleRow(
                    title: 'Join rooms muted',
                    subtitle: 'Keep your mic off until you tap unmute',
                    value: prefs.joinMuted,
                    onChanged: prefs.setJoinMuted,
                  ),
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('Playback & notifications'),
                  _ValueRow(
                    title: 'Sync tolerance',
                    subtitle:
                        'Re-align if drift exceeds '
                        '${DriftPolicy.defaultSeekThreshold}s',
                    trailing: StatusPill(
                      '${DriftPolicy.defaultSeekThreshold}s',
                    ),
                  ),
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
                        diagnostics: telemetry.diagnostics,
                        onChanged: telemetry.change,
                      ),
                  ],
                  const SizedBox(height: SyncRoom.section),
                  const SectionHeader('Coming later'),
                  const _ValueRow(
                    title: 'Auto-duck show audio',
                    subtitle: 'Lower video volume when a friend speaks',
                    trailing: Icon(Icons.volume_down_outlined),
                  ),
                  const _ValueRow(
                    title: 'Floating video bubbles',
                    subtitle: 'Cameras stay off for now',
                    trailing: Icon(Icons.videocam_off_outlined),
                  ),
                  if (isGuest) ...[
                    const SizedBox(height: SyncRoom.section),
                    const SectionHeader('Keep your account'),
                    GlassCard(
                      padding: const EdgeInsets.all(SyncRoom.gutterLg),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'You’re signed in as a guest. Link Google to '
                              'keep your name and rooms on another phone.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: SyncRoom.gutterMd),
                          GlassPillButton(
                            dense: true,
                            icon: Icons.link,
                            label: 'Link Google',
                            onPressed: busy ? null : onLinkGoogle,
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: SyncRoom.section),
                  GlassCard(
                    radius: SyncRoom.radiusXl,
                    color: scheme.surfaceContainerLowest.withValues(alpha: 0.6),
                    onTap: busy ? null : onSignOut,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.logout, size: 18, color: scheme.tertiary),
                        const SizedBox(width: SyncRoom.gutterSm),
                        Text(
                          'Sign out',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.tertiary,
                          ),
                        ),
                      ],
                    ),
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
            ? 'Open your phone’s Settings → Apps → Watch Party → Notifications. '
                  'Your phone may call this App notifications. '
                  'Return here to refresh the permission status.'
            : 'Open Settings → Notifications → Watch Party to change permission. '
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
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Room invites', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Semantics(
            liveRegion: true,
            child: Text(_label, style: theme.textTheme.bodyMedium),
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
              spacing: SyncRoom.gutterSm,
              children: [
                if (hasSettingsPath)
                  TextButton(
                    onPressed: _settingsHelp,
                    child: const Text('Notification settings'),
                  ),
                if (_push != null)
                  TextButton(
                    onPressed: _checking ? null : _refresh,
                    child: const Text('Refresh status'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.title,
    required this.subtitle,
    required this.value,
    this.onChanged,
  });
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => _ValueRow(
    title: title,
    subtitle: subtitle,
    trailing: Switch(value: value, onChanged: onChanged),
  );
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.title,
    required this.subtitle,
    required this.trailing,
  });
  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: SyncRoom.gutterSm),
      child: GlassCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: SyncRoom.gutterSm),
            trailing,
          ],
        ),
      ),
    );
  }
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

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Your name'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      textCapitalization: TextCapitalization.words,
      maxLength: 40,
      decoration: const InputDecoration(hintText: 'Name your crew sees'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}
