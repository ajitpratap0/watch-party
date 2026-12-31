import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/friends/friends_screen.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/theme/syncroom.dart';

import 'support/harness.dart';
import 'support/screens.dart';

void main() {
  testWidgets(
    'Home Edit hides an open Forget prompt when the account changes',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = phone;
      addTearDown(t.view.reset);
      final prefs = await testRecentRooms({'ABCDEFGH': 'First room'});
      await t.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: HomeScreen(
              api: fakeApi(),
              userName: 'Alex',
              isGuest: false,
              onManageApps: () {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Edit'));
      await t.pumpAndSettle();
      await t.tap(find.text('Edit'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Forget First room'));
      await t.pumpAndSettle();
      expect(find.text('Forget First room?'), findsOneWidget);
      final oldForget = t
          .widget<TextButton>(find.widgetWithText(TextButton, 'Forget'))
          .onPressed!;
      await prefs.bindAccount('account-b');
      await prefs.rememberRoom('ABCDEFGH', 'Second room');
      await t.pumpAndSettle();
      expect(find.textContaining('First room'), findsNothing);
      expect(find.text('Forget'), findsNothing);
      oldForget();
      await t.pumpAndSettle();
      await t.tap(find.text('Close'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
      expect(prefs.recentRooms.single.title, 'Second room');
      expect(find.text('Second room'), findsOneWidget);
    },
  );
  testWidgets('unavailable contacts have no invented count or invitation', (
    t,
  ) async {
    final routes = <String, Object?>{};
    await t.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(api: fakeApi(routes), userName: 'Alex'),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('Couldn’t load friends'), findsOneWidget);
    expect(find.textContaining('0 FRIENDS'), findsNothing);
    expect(find.text('Copy friend invite'), findsNothing);
    routes['GET /api/friends'] = sampleFriends();
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.byTooltip('Copy code'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Decline'), findsWidgets);
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Profile opens the Yapcorn licence page', (t) async {
    t.view.physicalSize = phone;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(await figmaScreens()['profile']!());
    final licences = find.text('Open-source licences');
    await t.scrollUntilVisible(licences, 200);
    await t.pumpAndSettle();
    await t.tap(licences);
    await t.pumpAndSettle();
    expect(find.widgetWithText(LicensePage, 'Yapcorn'), findsOneWidget);
    final theme = Theme.of(t.element(find.byType(LicensePage)));
    expect(theme.brightness, Brightness.dark);
  });
  testWidgets('Profile opens the policy pages', (t) async {
    t.view.physicalSize = phone;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final opened = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      opened.add((call.arguments as Map)['url'] as String);
      return true;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await t.pumpWidget(await figmaScreens()['profile']!());
    for (final (title, path) in [
      ('Privacy Policy', '/privacy'),
      ('Terms of use', '/terms'),
    ]) {
      await t.scrollUntilVisible(find.text(title), 200);
      await t.pumpAndSettle();
      await t.tap(find.text(title));
      await t.pumpAndSettle();
      expect(Uri.parse(opened.removeLast()).path, path);
    }
  });
  testWidgets('guest link describes local history and opens from identity', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final prefs = await testPrefs();
    var links = 0;
    await t.pumpWidget(
      app(
        prefs,
        ProfileView(
          name: 'Alex',
          how: 'Guest',
          isGuest: true,
          prefs: prefs,
          theme: SyncRoom.dark(),
          errorColor: Colors.red,
          onEdit: () {},
          onLinkGoogle: () => links++,
          onSignOut: () {},
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('on this phone'), findsWidgets);
    expect(find.textContaining('keep your name and rooms'), findsNothing);
    await t.tap(find.text('Link Google').hitTestable());
    await t.pump();
    expect(links, 1);
  });
  test(
    'a friend invitation explains the destination and distinguishes room codes',
    () {
      final text = FriendsScreen.inviteText('Jordan', code: 'FRIEND');
      expect(text, contains('Friends'));
      expect(text, contains('Add friend'));
      expect(text, contains('FRIEND'));
      expect(text, isNot(contains('room code')));
    },
  );
}
