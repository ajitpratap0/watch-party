import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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
import '../party/hold_banner.dart' show NoticeStrip;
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
          savingName: auth.namingGuest,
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
    this.savingName,
    this.initialTab = 0,
  });
  final String userName;
  final bool isGuest;
  final ApiClient api;
  final VoidCallback onProfile;
  final Future<void> Function()? onLinkGoogle;
  final int initialTab;
  final String? account;

  /// True while a new guest's name is on its way. Null: don't ask for one.
  final ValueListenable<bool>? savingName;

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
    final rail = Layout.rail(context);
    final profile = _ProfileButton(
      name: widget.userName,
      onTap: widget.onProfile,
    );
    final title = switch (_tab) {
      1 => context.text.shellCrewTitle,
      2 => context.text.shellAppsTitle,
      _ => null,
    };
    final content = Column(
      children: [
        if (!rail || title != null)
          GlassHeader(
            leading: title == null
                ? const CinemaMark()
                : Padding(
                    padding: const EdgeInsetsDirectional.only(end: 12),
                    child: _TabTitle(title),
                  ),
            trailing: rail ? null : profile,
          )
        else
          SizedBox(height: MediaQuery.paddingOf(context).top + 16),
        if (widget.savingName case final saving?
            when widget.isGuest && widget.userName.trim().isEmpty)
          ValueListenableBuilder(
            valueListenable: saving,
            builder: (context, saving, _) => saving
                ? const SizedBox.shrink()
                : NoticeStrip(
                    icon: Icons.badge_outlined,
                    text: context.text.shellFriendsSeeYouAsGuest,
                    action: TextButton(
                      onPressed: widget.onProfile,
                      child: Text(context.text.shellAddYourName),
                    ),
                  ),
          ),
        if (MediaQuery.viewInsetsOf(context).bottom == 0)
          NetflixSharePrompt(account: widget.account, onReview: _reviewNetflix),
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
    );
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: AmbientBackdrop(
        child: Row(
          children: [
            if (rail) _Rail(tab: _tab, onSelect: _select, profile: profile),
            // Turning the phone must not rebuild a half-finished lookup.
            Expanded(
              key: const ValueKey('tab-content'),
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: rail,
                child: SafeArea(top: false, bottom: rail, child: content),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: rail
          ? null
          : GlassDock(
              child: Row(
                children: [
                  for (final (i, icon, label) in _destinations(context.text))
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

List<(int, IconData, String)> _destinations(AppText text) => [
  (0, Icons.home_rounded, text.tabHome),
  (1, Icons.group_rounded, text.tabFriends),
  (2, Icons.grid_view_rounded, text.tabApps),
];

class _TabTitle extends StatelessWidget {
  const _TabTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        header: true,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text,
            maxLines: 1,
            style: Theme.of(context).textTheme.headlineLarge,
          ),
        ),
      ),
    ),
  );
}

/// Navigation down the side, for tablets and phones held sideways.
class _Rail extends StatelessWidget {
  const _Rail({
    required this.tab,
    required this.onSelect,
    required this.profile,
  });
  final int tab;
  final ValueChanged<int> onSelect;
  final Widget profile;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final short = MediaQuery.sizeOf(context).height < 480;
    final gap = SizedBox(height: short ? 4 : 16);
    return ColoredBox(
      color: SyncRoom.bar(s),
      child: SafeArea(
        right: false,
        child: SizedBox(
          width: 88,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: short ? 6 : 16),
            child: Column(
              children: [
                if (!short) ...[
                  const CinemaMark(compact: true),
                  const SizedBox(height: 24),
                ],
                Expanded(
                  child: SingleChildScrollView(
                    primary: false,
                    child: Column(
                      children: [
                        for (final (i, icon, label) in _destinations(
                          context.text,
                        )) ...[
                          if (i > 0) gap,
                          _NavItem(
                            icon: icon,
                            label: label,
                            selected: tab == i,
                            onTap: () => onSelect(i),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                profile,
              ],
            ),
          ),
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
      message: context.text.shellProfileSettings,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: InitialsAvatar(name: name, size: 42),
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
                  width: 64,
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
                    size: 22,
                    color: selected ? Colors.white : fg,
                  ),
                ),
                const SizedBox(height: 4),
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
