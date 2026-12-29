import 'src/title_candidate.dart';

// Reproduce with dart tool/train_title_classifier.dart from app/.
const _weights = [
  -1.679846,
  4.395830,
  3.931187,
  3.011606,
  -8.706860,
  -1.017917,
];

/// An editable suggestion only. [context] must have its link removed first.
/// The model never reads the clipboard, performs a lookup or stores input.
String? suggestedTitle(String context) {
  final candidate = titleCandidate(context);
  if (candidate == null) return null;
  var score = 0.0;
  for (var i = 0; i < _weights.length; i++) {
    score += candidate.features[i] * _weights[i];
  }
  // Require roughly 3:1 model odds. These are synthetic training examples,
  // so this margin is an abstention policy, not a real-world accuracy claim.
  return score >= 1.1 ? candidate.title : null;
}
