/// Parses positive amounts with up to two decimal places.
/// Accepts 1234,56, 1.234,56, 1234.56, and whole amounts.
double? parsePositiveAmount(String input) {
  final value = input
      .replaceFirst(RegExp(r'^\s*R\$\s*'), '')
      .trim();
  if (!RegExp(r'^\d+(?:[,.]\d{1,2})?$').hasMatch(value) &&
      !RegExp(r'^\d{1,3}(?:\.\d{3})+(?:,\d{1,2})?$').hasMatch(value)) {
    return null;
  }

  final grouped = RegExp(r'^\d{1,3}(?:\.\d{3})+(?:,\d{1,2})?$')
      .hasMatch(value);
  final normalized = (grouped ? value.replaceAll('.', '') : value)
      .replaceAll(',', '.');
  final amount = double.tryParse(normalized);
  return amount != null &&
          amount.isFinite &&
          amount > 0 &&
          amount <= 9999999999.99
      ? amount
      : null;
}
