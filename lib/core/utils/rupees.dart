/// "₹350", "₹1,200", "₹1,20,000": whole rupees grouped the Indian way
/// (last three digits, then pairs), matching the web catalog's en-IN format.
/// Done by hand because the app doesn't pull in the intl package.
String rupees(int amount) {
  final digits = amount.abs().toString();
  final sign = amount < 0 ? '-' : '';
  if (digits.length <= 3) return '$sign₹$digits';

  final head = digits.substring(0, digits.length - 3);
  final tail = digits.substring(digits.length - 3);
  final pairs = <String>[];
  for (var end = head.length; end > 0; end -= 2) {
    pairs.insert(0, head.substring(end - 2 < 0 ? 0 : end - 2, end));
  }
  return '$sign₹${pairs.join(',')},$tail';
}
