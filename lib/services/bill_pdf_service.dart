import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../core/data/providers.dart';
import '../models/fetched_bill.dart';

/// Builds a clean one-page PDF slip from a fetched bill, for the Vault
/// and sharing. Values are exactly the ones parsed from the official
/// bill page; the source domain and the not-affiliated note are printed
/// on the slip.
class BillPdfService {
  static Future<File> buildSlipPdf({
    required BillProvider provider,
    required FetchedBill bill,
  }) async {
    final rows = <(String, String)>[
      if (bill.consumerName != null) ('Name', bill.consumerName!),
      if (bill.address != null) ('Address', bill.address!),
      ('Reference No', bill.reference),
      if (bill.customerId != null) ('Customer ID', bill.customerId!),
      if (bill.billingMonth != null) ('Billing Month', bill.billingMonth!),
      if (bill.issueDate != null) ('Issue Date', bill.issueDate!),
      if (bill.dueDate != null) ('Due Date', bill.dueDate!),
      if (bill.meterNo != null) ('Meter No', bill.meterNo!),
      if (bill.tariff != null) ('Tariff', bill.tariff!),
      if (bill.units != null) ('Units Consumed', bill.units!),
      if (bill.currentBill != null) ('Current Bill', bill.currentBill!),
      if (bill.arrears != null) ('Arrears', bill.arrears!),
      if (bill.amountWithinDueDate != null)
        ('Payable Within Due Date', bill.amountWithinDueDate!),
      if (bill.amountAfterDueDate != null)
        ('Payable After Due Date', bill.amountAfterDueDate!),
      ...bill.extra.entries.map((e) => (e.key, e.value)),
    ];

    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text('${provider.code} — Electricity Bill',
                style: const pw.TextStyle(
                    fontSize: 20, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            pw.Text(provider.nameEn, style: const pw.TextStyle(fontSize: 11)),
            pw.SizedBox(height: 16),
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
              columnWidths: const {
                0: pw.FlexColumnWidth(2),
                1: pw.FlexColumnWidth(3),
              },
              children: [
                for (final (label, value) in rows)
                  pw.TableRow(children: [
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(6),
                      child: pw.Text(label,
                          style: const pw.TextStyle(
                              fontSize: 11, fontWeight: pw.FontWeight.bold)),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(6),
                      child: pw.Text(value,
                          style: const pw.TextStyle(fontSize: 11)),
                    ),
                  ]),
              ],
            ),
            pw.SizedBox(height: 16),
            pw.Text(
              'Fetched from the official website ${Uri.parse(provider.url).host} '
              'by Asan Bill Viewer, an independent unofficial app. '
              'Not affiliated with the Government of Pakistan, PITC or '
              '${provider.code}.',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
            ),
          ],
        ),
      ),
    );

    final dir = await getTemporaryDirectory();
    final file = File(
        '${dir.path}/bill_${provider.id}_${DateTime.now().millisecondsSinceEpoch}.pdf');
    await file.writeAsBytes(await doc.save());
    return file;
  }
}
