import 'package:material_ui/material_ui.dart';

import 'api/api_client.dart';
import 'home/home_screen.dart';

void main() {
  runApp(WatchPartyApp(api: ApiClient()));
}

class WatchPartyApp extends StatelessWidget {
  const WatchPartyApp({super.key, required this.api});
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
      home: HomeScreen(api: api),
    );
  }
}
