import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:material_ui/material_ui.dart';

import 'api/api_client.dart';
import 'auth/auth_service.dart';
import 'firebase_options.dart';
import 'home/home_screen.dart';

/// --dart-define=AUTH_EMULATOR=10.0.2.2:9099 to sign in against the local Auth emulator.
const _authEmulator = String.fromEnvironment('AUTH_EMULATOR');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  if (_authEmulator.isNotEmpty) {
    final [host, port] = _authEmulator.split(':');
    await FirebaseAuth.instance.useAuthEmulator(host, int.parse(port));
  }
  final auth = AuthService();
  runApp(
    WatchPartyApp(
      auth: auth,
      api: ApiClient(token: auth.idToken),
    ),
  );
}

class WatchPartyApp extends StatelessWidget {
  const WatchPartyApp({super.key, required this.auth, required this.api});
  final AuthService auth;
  final ApiClient api;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Watch Party',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
      ),
      home: HomeScreen(auth: auth, api: api),
    );
  }
}
