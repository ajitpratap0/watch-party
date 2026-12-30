import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../apps/apps_screen.dart';
import '../auth/auth_service.dart';
import '../friends/friends_screen.dart';
import '../home/cinema_banner.dart';
import '../home/home_screen.dart';
import '../home/welcome_screen.dart';
import '../links/invite_links.dart';
import '../links/netflix_share_prompt.dart';
import '../party/account_room_guard.dart';
import '../party/create_party_screen.dart';
import '../prefs/app_prefs.dart';
import '../profile/profile_screen.dart';
import '../push/push_service.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Signed out: the welcome screen. Signed in: Home, Friends and Apps under
/// a shared masthead and navigation bar.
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
          account: user.uid,
          userName: user.displayName ?? '',
          isGuest: user.isAnonymous,
          api: api,
          onProfile: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ProfileScreen(auth: auth, api: api),
            ),
          ),
          onLinkGoogle: AuthService.googleAvailable
              ? auth.signInWithGoogle
              : null,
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
    this.account,
    this.initialTab = 0,
  });
  final String userName;
  final bool isGuest;
  final ApiClient api;
  final VoidCallback onProfile;
  final Future<void> Function()? onLinkGoogle;
  final int initialTab;
  final String? account;

  @override
  State<SignedInShell> createState() => _SignedInShellState();
}

class _SignedInShellState extends State<SignedInShell> {
  late int _tab = widget.initialTab;
  int _selection = 0;

  void _select(int tab) {
    if (_tab == tab) return;
    setState(() {
      _tab = tab;
      _selection++;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Manage opens a top-level tab. Let sheets and pushed screens pop first,
    // then return to Home before handing Back to the platform.
    return PopScope<Object?>(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _select(0);
      },
      child: _buildTabs(),
    );
  }

  void _reviewNetflix(String ref) {
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    final api = widget.api;
    final name = widget.userName;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AccountRoomGuard(
          prefs: prefs,
          generation: generation,
          builder: (_, _) => CreatePartyScreen(
            api: api,
            userName: name,
            sharedNetflixRef: ref,
          ),
        ),
      ),
    );
  }

  Widget _buildTabs() {
    // A lookup can finish between selecting a tab and the next build.
    // Returning to the same tab must not revive an earlier selection.
    final selection = _selection;
    bool selectionIsCurrent() => mounted && selection == _selection;
    final tabs = [
      HomeScreen(
        active: _tab == 0,
        selectionIsCurrent: selectionIsCurrent,
        api: widget.api,
        userName: widget.userName,
        isGuest: widget.isGuest,
        onManageApps: () => _select(2),
        onLinkGoogle: widget.onLinkGoogle,
      ),
      FriendsScreen(
        active: _tab == 1,
        selectionIsCurrent: selectionIsCurrent,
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
              leading: const CinemaMark(),
              trailing: _ProfileButton(
                name: widget.userName,
                onTap: widget.onProfile,
              ),
            ),
            if (MediaQuery.viewInsetsOf(context).bottom == 0)
              NetflixSharePrompt(
                account: widget.account,
                onReview: _reviewNetflix,
              ),
            Expanded(
              child: IndexedStack(
                index: _tab,
                children: [
                  for (final (index, tab) in tabs.indexed)
                    TickerMode(enabled: index == _tab, child: tab),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: GlassDock(
        child: Row(
          children: [
            for (final (i, icon, label) in const [
              (0, Icons.home_rounded, 'Home'),
              (1, Icons.group_rounded, 'Friends'),
              (2, Icons.grid_view_rounded, 'Apps'),
            ])
              Expanded(
                child: _NavItem(
                  icon: icon,
                  label: label,
                  selected: _tab == i,
                  onTap: () => _select(i),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ProfileButton extends StatelessWidget {
  const _ProfileButton({required this.name, required this.onTap});
  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Profile & settings',
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: InitialsAvatar(name: name, size: 38),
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
    final fg = selected ? s.onSurface : s.onSurfaceVariant;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  width: 60,
                  height: 32,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  decoration: BoxDecoration(
                    gradient: selected ? SyncRoom.night : null,
                    borderRadius: Glass.pill,
                  ),
                  child: Icon(
                    icon,
                    size: 21,
                    color: selected ? Colors.white : fg,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(color: fg),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
