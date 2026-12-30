/// How long ago [then] was, for labels such as "Offline copy saved 2 h ago";
/// older than a week it gives the date, as "on 2026-12-01".
String describeAge(DateTime then, {DateTime? now}) {
  final age = (now ?? DateTime.now()).difference(then);
  if (age.inMinutes < 1) return 'just now';
  if (age.inMinutes < 60) return '${age.inMinutes} min ago';
  if (age.inHours < 24) return '${age.inHours} h ago';
  if (age.inDays == 1) return '1 day ago';
  if (age.inDays < 7) return '${age.inDays} days ago';
  final local = then.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return 'on ${local.year}-${two(local.month)}-${two(local.day)}';
}
