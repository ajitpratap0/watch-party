// Keep this aligned with MAX_REPORT_POS in server/src/protocol.ts.
const maxCompanionSeconds = 48 * 3600;

/// Elapsed time, never a seek. The last four digits are minutes and seconds
/// on numeric keyboards where a colon may not be available.
int? parseCompanionTime(String input) {
  final text = input.trim();
  if (text.length > 8) return null;
  final parts =
      RegExp(r'^(?:(\d{1,2}):)?(\d{1,2}):(\d{2})$').firstMatch(text) ??
      RegExp(r'^(\d{1,2})?(\d{2})(\d{2})$').firstMatch(text);
  if (parts == null || (parts[1] != null && parts[2]!.length != 2)) return null;
  final hours = int.parse(parts[1] ?? '0');
  final minutes = int.parse(parts[2]!);
  final seconds = int.parse(parts[3]!);
  if (minutes >= 60 || seconds >= 60) return null;
  final total = hours * 3600 + minutes * 60 + seconds;
  return total <= maxCompanionSeconds ? total : null;
}
