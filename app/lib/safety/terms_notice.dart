import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../links/invite_links.dart' show inviteBase;

/// Shown before anyone can sign in, and so before they can chat or join.
class TermsNotice extends StatelessWidget {
  const TermsNotice({super.key, this.style});
  final TextStyle? style;

  static Future<void> _open(BuildContext context, String path) async {
    final messenger = ScaffoldMessenger.of(context);
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(inviteBase).replace(path: path),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      // No browser is available.
    }
    if (!opened && messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Couldn’t open the page.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'By continuing, you confirm you’re 18 or over and agree to the '
        'Terms and Privacy Policy.',
        style: style,
      ),
      Wrap(
        children: [
          for (final (label, path) in const [
            ('Read the Terms', '/terms'),
            ('Read the Privacy Policy', '/privacy'),
          ])
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                padding: const EdgeInsetsDirectional.only(end: 12),
              ),
              onPressed: () => _open(context, path),
              child: Text(label),
            ),
        ],
      ),
    ],
  );
}
