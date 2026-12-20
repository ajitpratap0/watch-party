import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../apps/apps_screen.dart';
import '../auth/auth_service.dart';
import '../friends/friends_screen.dart';
import '../home/home_screen.dart';
import '../home/welcome_screen.dart';
import '../links/invite_links.dart';
import '../profile/profile_screen.dart';
import '../push/push_service.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Signed out: the welcome screen. Signed in: Home, Friends and Apps under
/// the floating glass top bar and bottom dock from the Figma file.
class AppShell extends StatelessWidget {
  const AppShell({
    super.key,
    required this.auth,
    required this.api,
    this.inviteLinks,
    this.pushMessages,
  });
  final AuthService auth;
  final ApiClient api;

  /// Opened invite links; joined once signed in. Null: links are ignored.
  final InviteLinks? inviteLinks;

  /// Party pushes that arrive while the app is open (shown as a banner).
  final Stream<PushPayload>? pushMessages;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: auth.userChanges,
      initialData: auth.user,
      builder: (context, snap) {
        final user = snap.data;
        if (user == null) return WelcomeScreen(auth: auth, api: api);
        final shell = SignedInShell(
          key: ValueKey(user.uid),
          userName: user.displayName ?? '',
          isGuest: user.isAnonymous,
          api: api,
          onProfile: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ProfileScreen(auth: auth, api: api),
            ),
          ),
          onLinkGoogle: auth.signInWithGoogle,
        );
        final links = inviteLinks;
        if (links == null) return shell;
        final messages = pushMessages;
        return InviteLinkJoiner(
          key: ValueKey(user.uid),
          links: links,
          api: api,
          child: messages == null
              ? shell
              : PushBanner(messages: messages, links: links, child: shell),
        );
      },
    );
  }
}

/// The three tabs. Separate from Firebase so screenshots and tests can
/// build it with a fake user.
class SignedInShell extends StatefulWidget {
  const SignedInShell({
    super.key,
    required this.userName,
    required this.isGuest,
    required this.api,
    required this.onProfile,
    this.onLinkGoogle,
    this.initialTab = 0,
  });
  final String userName;
  final bool isGuest;
  final ApiClient api;
  final VoidCallback onProfile;
  final Future<void> Function()? onLinkGoogle;
  final int initialTab;

  @override
  State<SignedInShell> createState() => _SignedInShellState();
}

class _SignedInShellState extends State<SignedInShell> {
  late int _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    final tabs = [
      HomeScreen(
        active: _tab == 0,
        api: widget.api,
        userName: widget.userName,
        isGuest: widget.isGuest,
        onManageApps: () => setState(() => _tab = 2),
        onLinkGoogle: widget.onLinkGoogle,
      ),
      FriendsScreen(
        active: _tab == 1,
        api: widget.api,
        userName: widget.userName,
      ),
      const AppsScreen(),
    ];
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: AmbientBackdrop(
        child: Column(
          children: [
            GlassHeader(
              leading: const _Brand(),
              trailing: _ProfileButton(
                name: widget.userName,
                onTap: widget.onProfile,
              ),
            ),
            Expanded(
              child: IndexedStack(index: _tab, children: tabs),
            ),
          ],
        ),
      ),
      bottomNavigationBar: GlassDock(
        child: Row(
          children: [
            for (final (i, icon, label) in const [
              (0, Icons.home_outlined, 'Home'),
              (1, Icons.group_outlined, 'Friends'),
              (2, Icons.apps, 'Apps'),
            ])
              Expanded(
                child: _NavItem(
                  icon: icon,
                  label: label,
                  selected: _tab == i,
                  onTap: () => setState(() => _tab = i),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: s.primary,
            borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
          ),
          child: Icon(Icons.smart_display, size: 18, color: s.onPrimary),
        ),
        const SizedBox(width: SyncRoom.gutterSm),
        Flexible(
          child: Text(
            'SyncRoom',
            style: theme.textTheme.titleLarge?.copyWith(letterSpacing: -0.45),
          ),
        ),
      ],
    );
  }
}

class _ProfileButton extends StatelessWidget {
  const _ProfileButton({required this.name, required this.onTap});
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Tooltip(
      message: 'Profile & settings',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: InitialsAvatar(
            name: name,
            size: 36,
            ring: s.primary.withValues(alpha: 0.4),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final fg = selected ? s.onPrimary : s.onSurfaceVariant;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? s.primary : Colors.transparent,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Flex(
              direction: MediaQuery.textScalerOf(context).scale(12) > 16
                  ? Axis.vertical
                  : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: fg),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: fg),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
