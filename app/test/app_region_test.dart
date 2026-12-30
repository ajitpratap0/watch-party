import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/apps/app_region.dart';
import 'package:watch_party/apps/apps_screen.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

void main() {
  AppRegion at(String? country, double hours) =>
      AppRegion.detect(country, Duration(minutes: (hours * 60).round()));

  test('the phone’s country decides when its clock agrees', () {
    expect(at('IN', 5.5), AppRegion.india);
    expect(at('us', -5), AppRegion.unitedStates);
    expect(at('CA', -3.5), AppRegion.canada);
    expect(at('GB', 1), AppRegion.unitedKingdom);
    expect(at('IE', 0), AppRegion.unitedKingdom);
    expect(at('AE', 4), AppRegion.gulf);
    expect(at('SA', 3), AppRegion.gulf);
    expect(at('AU', 9.5), AppRegion.australia);
  });

  test('the clock settles settings that do not match the place', () {
    expect(at('US', 5.5), AppRegion.india);
    expect(at(null, 5.5), AppRegion.india);
    expect(at('IN', 4), AppRegion.gulf);
    expect(at('IN', 0), AppRegion.unitedKingdom);
    expect(at('IN', -8), AppRegion.unitedStates);
    expect(at('IN', 11), AppRegion.australia);
    expect(at('IN', 9), AppRegion.elsewhere);
  });

  test('countries without a list get the worldwide one', () {
    expect(at('SG', 8), AppRegion.elsewhere);
    expect(at('LK', 5.5), AppRegion.elsewhere);
    expect(at(null, 0), AppRegion.elsewhere);
  });

  test('every region reaches every app once and offers YouTube', () {
    for (final region in AppRegion.values) {
      expect(region.apps, contains(StreamingApp.youtube));
      expect(region.allApps, hasLength(StreamingApp.all.length));
      expect(region.allApps.toSet(), StreamingApp.all.toSet());
    }
  });

  test('a chosen country is kept and beats the guess', () async {
    await testPrefs();
    final store = await SharedPreferences.getInstance();
    final prefs = AppPrefs(store, detectedRegion: AppRegion.gulf);
    expect(prefs.region, AppRegion.gulf);
    await prefs.setRegion(AppRegion.unitedKingdom);
    final again = AppPrefs(store, detectedRegion: AppRegion.gulf);
    expect(again.region, AppRegion.unitedKingdom);
  });

  testWidgets('changing the country reorders the apps, hiding none', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, const Scaffold(body: AppsScreen())));
    double y(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(y('Willow'), greaterThan(y('Popular in other countries')));

    await tester.tap(find.text('Show apps for'));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('India').last),
      isSemantics(label: 'India', isSelected: true, hasTapAction: true),
    );
    await tester.tap(find.text('United States'));
    await tester.pumpAndSettle();
    expect(prefs.region, AppRegion.unitedStates);
    expect(y('Willow'), lessThan(y('Popular in other countries')));
    expect(y('Zee5'), greaterThan(y('Popular in other countries')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the picker starts with this country and saved apps', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testPrefs();
    await prefs.setRegion(AppRegion.australia);
    if (!prefs.isLinked(StreamingApp.zee5)) {
      await prefs.setLinked(StreamingApp.zee5, true);
    }
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: fakeApi({}))));
    await tester.pumpAndSettle();
    expect(find.text('Kayo Sports'), findsOneWidget);
    expect(find.text('Zee5'), findsOneWidget);
    expect(find.text('Shahid'), findsNothing);

    await tester.tap(find.text('More apps'));
    await tester.pumpAndSettle();
    expect(find.text('Shahid'), findsOneWidget);
    expect(find.text('More apps'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
