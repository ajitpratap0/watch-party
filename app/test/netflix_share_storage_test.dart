import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/links/netflix_shares.dart';
import 'package:watch_party/prefs/app_prefs.dart';

void main() {
  testWidgets('stalled private storage cannot block native scope or sign-out', (
    tester,
  ) async {
    const storage = MethodChannel('plugins.flutter.io/shared_preferences');
    const shares = MethodChannel('app.watchparty/netflix_share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final blocked = Completer<bool>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'getAll') return <String, Object>{};
      return blocked.future;
    });
    messenger.setMockMethodCallHandler(shares, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      blocked.complete(false);
      messenger.setMockMethodCallHandler(storage, null);
      messenger.setMockMethodCallHandler(shares, null);
    });
    SharedPreferences.resetStatic();
    final prefs = await AppPrefs.load();
    await prefs.bindAccount('one');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final inbox = NetflixShares(prefs, await SharedPreferences.getInstance());
    addTearDown(inbox.dispose);
    await tester.pump(const Duration(seconds: 2));
    expect(calls.last.method, 'take');
    await prefs.bindAccount(null);
    var finished = false;
    unawaited(
      inbox.whenBound.then((_) {
        finished = true;
      }),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(finished, isTrue);
    expect(calls.last.arguments, isNull);
  });
}
