/// A bill fetched directly from the utility's official website and parsed
/// into fields for the native slip screen.
///
/// Every field is nullable: only values actually found in the official
/// bill page are set. Nothing is invented or estimated.
class FetchedBill {
  const FetchedBill({
    required this.providerId,
    required this.reference,
    this.consumerName,
    this.address,
    this.customerId,
    this.billingMonth,
    this.issueDate,
    this.dueDate,
    this.readingDate,
    this.meterNo,
    this.tariff,
    this.units,
    this.currentBill,
    this.arrears,
    this.amountWithinDueDate,
    this.amountAfterDueDate,
    this.extra = const {},
  });

  final String providerId;

  /// The reference number the user entered (digits only).
  final String reference;

  final String? consumerName;
  final String? address;
  final String? customerId;
  final String? billingMonth;
  final String? issueDate;
  final String? dueDate;
  final String? readingDate;
  final String? meterNo;
  final String? tariff;
  final String? units;
  final String? currentBill;
  final String? arrears;
  final String? amountWithinDueDate;
  final String? amountAfterDueDate;

  /// Any other labelled rows found on the bill, in page order.
  final Map<String, String> extra;

  /// Amount within due date as whole rupees, when parseable.
  int? get amountRs {
    final raw = amountWithinDueDate;
    if (raw == null) return null;
    final digits = raw.replaceAll(RegExp(r'[^0-9.]'), '');
    final value = double.tryParse(digits);
    return value?.round();
  }

  /// Due date as a [DateTime] when the bill prints a recognisable date
  /// (dd-MMM-yyyy, dd/MM/yyyy, dd-MM-yyyy, yyyy-MM-dd).
  DateTime? get dueDateParsed {
    final raw = dueDate?.trim();
    if (raw == null || raw.isEmpty) return null;
    const months = {
      'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
      'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    };
    var m = RegExp(r'(\d{1,2})[-/ ]([A-Za-z]{3,9})[-/ ](\d{4})')
        .firstMatch(raw);
    if (m != null) {
      final month = months[m.group(2)!.substring(0, 3).toLowerCase()];
      if (month != null) {
        return DateTime(int.parse(m.group(3)!), month, int.parse(m.group(1)!));
      }
    }
    m = RegExp(r'(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(raw);
    if (m != null) {
      return DateTime(
          int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
    }
    m = RegExp(r'(\d{1,2})[-/](\d{1,2})[-/](\d{4})').firstMatch(raw);
    if (m != null) {
      return DateTime(
          int.parse(m.group(3)!), int.parse(m.group(2)!), int.parse(m.group(1)!));
    }
    return null;
  }

  /// True when enough real bill fields were found to show a slip.
  bool get hasBillData =>
      amountWithinDueDate != null ||
      dueDate != null ||
      billingMonth != null ||
      consumerName != null;
}
