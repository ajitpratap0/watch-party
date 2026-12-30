import 'streaming_apps.dart';

/// Where someone watches, which decides the streaming apps they see first.
/// Every other app stays one tap away.
enum AppRegion {
  india('India', [
    StreamingApp.jioHotstar,
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.appleTv,
    StreamingApp.zee5,
    StreamingApp.sonyLiv,
  ]),
  unitedStates('United States', [
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.disneyPlus,
    StreamingApp.hboMax,
    StreamingApp.appleTv,
    StreamingApp.willow,
  ]),
  canada('Canada', [
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.disneyPlus,
    StreamingApp.jioHotstar,
    StreamingApp.appleTv,
    StreamingApp.willow,
  ]),
  unitedKingdom('UK and Ireland', [
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.disneyPlus,
    StreamingApp.hboMax,
    StreamingApp.appleTv,
    StreamingApp.jioHotstar,
    StreamingApp.skyGo,
    StreamingApp.now,
  ]),
  gulf('Gulf countries', [
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.shahid,
    StreamingApp.starzPlay,
    StreamingApp.osnPlus,
    StreamingApp.cricbuzz,
  ]),
  australia('Australia', [
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.disneyPlus,
    StreamingApp.hboMax,
    StreamingApp.appleTv,
    StreamingApp.kayo,
  ]),
  elsewhere('Somewhere else', [
    StreamingApp.netflix,
    StreamingApp.primeVideo,
    StreamingApp.youtube,
    StreamingApp.disneyPlus,
    StreamingApp.hboMax,
    StreamingApp.appleTv,
    StreamingApp.jioHotstar,
  ]);

  const AppRegion(this.label, this.apps);
  final String label;

  /// The apps to show first, in order.
  final List<StreamingApp> apps;

  /// Every app, with this region's first.
  List<StreamingApp> get allApps => [
    ...apps,
    ...StreamingApp.all.where((app) => !apps.contains(app)),
  ];

  /// A guess from the phone's language region and clock, with no permission.
  ///
  /// Phones in India are often set to "English (United States)", and people
  /// who move abroad often keep an Indian setting. The clock settles both.
  static AppRegion detect(String? countryCode, Duration utcOffset) {
    final byCountry = switch (countryCode?.toUpperCase()) {
      'IN' => india,
      'US' => unitedStates,
      'CA' => canada,
      'GB' || 'IE' => unitedKingdom,
      'AE' || 'SA' || 'QA' || 'KW' || 'OM' || 'BH' => gulf,
      'AU' => australia,
      _ => null,
    };
    final minutes = utcOffset.inMinutes;
    if (byCountry == null) {
      return countryCode == null && minutes == 330 ? india : elsewhere;
    }
    final fits = switch (byCountry) {
      india => minutes == 330,
      unitedStates => minutes >= -600 && minutes <= -240,
      canada => minutes >= -480 && minutes <= -150,
      unitedKingdom => minutes == 0 || minutes == 60,
      gulf => minutes == 180 || minutes == 240,
      australia => minutes >= 480 && minutes <= 660,
      elsewhere => true,
    };
    if (fits) return byCountry;
    return switch (minutes) {
      330 => india,
      180 || 240 => gulf,
      0 || 60 => unitedKingdom,
      >= -600 && <= -240 => unitedStates,
      570 || 600 || 630 || 660 => australia,
      _ => elsewhere,
    };
  }
}
