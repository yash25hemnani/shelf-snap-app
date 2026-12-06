// The banner on Home, set from the admin panel into config/app
class Announcement {
  final String text; // 280 characters at most, checked by the admin panel
  final Uri? link; // https only; opens in the browser

  const Announcement({required this.text, this.link});

  // Null unless the announcement is switched on and has text, so the card
  // only has to check for null
  static Announcement? fromConfig(Map<String, dynamic>? config) {
    final map = config?['announcement'];
    if (map is! Map || map['active'] != true) return null;

    final text = (map['text'] as String?)?.trim() ?? '';
    if (text.isEmpty) return null;

    final link = Uri.tryParse(map['link'] as String? ?? '');
    return Announcement(
      text: text,
      link: link != null && link.scheme == 'https' ? link : null,
    );
  }
}
