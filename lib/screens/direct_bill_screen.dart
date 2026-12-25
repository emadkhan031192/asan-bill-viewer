import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../core/data/providers.dart';
import '../core/l10n/strings.dart';
import '../core/theme/app_theme.dart';
import '../models/fetched_bill.dart';
import '../services/bill_pdf_service.dart';
import '../services/pitc_bill_service.dart';
import '../services/validators.dart';
import '../state/app_state.dart';
import '../widgets/official_badge.dart';
import 'viewer_screen.dart';

/// Direct-fetch bill screen for PITC DISCOs.
///
/// The app loads the official form + CAPTCHA image itself; the user
/// types the code, the app submits the official form and shows the
/// fetched bill as a native slip. The official site (WebView) stays
/// one tap away as a fallback, so the user is never stuck.
class DirectBillScreen extends ConsumerStatefulWidget {
  const DirectBillScreen({
    super.key,
    required this.provider,
    required this.reference,
  });

  final BillProvider provider;
  final String reference;

  @override
  ConsumerState<DirectBillScreen> createState() => _DirectBillScreenState();
}

class _DirectBillScreenState extends ConsumerState<DirectBillScreen> {
  late final PitcBillSession _session;
  final _codeController = TextEditingController();

  Uint8List? _captchaBytes;
  FetchedBill? _bill;
  String? _error;
  bool _loadingCode = true;
  bool _fetching = false;
  bool _savingPdf = false;
  String _ur = 'U';

  @override
  void initState() {
    super.initState();
    _session = PitcBillSession(widget.provider);
    _loadCode();
  }

  @override
  void dispose() {
    _session.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Strings get _strings =>
      Strings(Localizations.localeOf(context).languageCode);

  String _messageFor(PitcException e) {
    final strings = _strings;
    final base = switch (e.kind) {
      PitcErrorKind.wrongCaptcha => strings.wrongCaptcha,
      PitcErrorKind.notFound => strings.billNotFound,
      PitcErrorKind.invalidReference => strings.invalidReference,
      PitcErrorKind.network ||
      PitcErrorKind.parseFailed ||
      PitcErrorKind.server =>
        strings.fetchFailed,
    };
    final lines = <String>[base];
    final server = e.serverMessage;
    if (server != null && server.isNotEmpty && !base.contains(server)) {
      lines.add('($server)');
    }
    // Diagnostic detail: which step failed, so a screenshot pinpoints it.
    final stage = switch (e.stage) {
      PitcStage.formLoad => strings.stageFormLoad,
      PitcStage.captchaLoad => strings.stageCaptchaLoad,
      PitcStage.submit => strings.stageSubmit,
      PitcStage.parse => strings.stageParse,
      null => null,
    };
    if (stage != null) {
      lines.add(e.detail == null ? stage : '$stage · ${e.detail}');
    } else if (e.detail != null) {
      lines.add(e.detail!);
    }
    return lines.join('\n');
  }

  Future<void> _loadCode() async {
    setState(() {
      _loadingCode = true;
      _error = null;
    });
    try {
      final bytes = await _session.start();
      if (!mounted) return;
      setState(() {
        _captchaBytes = bytes;
        _loadingCode = false;
      });
    } on PitcException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCode = false;
        _error = _messageFor(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingCode = false;
        _error = _strings.fetchFailed;
      });
    }
  }

  Future<void> _refreshCode() async {
    setState(() => _loadingCode = true);
    try {
      final bytes = await _session.refreshCaptcha();
      if (!mounted) return;
      setState(() {
        _captchaBytes = bytes;
        _loadingCode = false;
        _codeController.clear();
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingCode = false;
        _error = _strings.fetchFailed;
      });
    }
  }

  Future<void> _submit() async {
    final code = _codeController.text.trim();
    if (code.isEmpty || _fetching) return;
    setState(() {
      _fetching = true;
      _error = null;
    });
    try {
      final bill = await _session.submit(
        reference: widget.reference,
        code: code,
        ur: _ur,
      );
      if (!mounted) return;
      setState(() {
        _bill = bill;
        _fetching = false;
      });
    } on PitcException catch (e) {
      if (!mounted) return;
      setState(() {
        _fetching = false;
        _error = _messageFor(e);
        _codeController.clear();
      });
      // The old code is spent either way — show a fresh one.
      await _refreshCode();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _fetching = false;
        _error = _strings.fetchFailed;
      });
    }
  }

  void _openOfficialSite() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ViewerScreen(
          provider: widget.provider,
          reference: widget.reference,
        ),
      ),
    );
  }

  Future<void> _saveBill(FetchedBill bill) async {
    ref.read(savedBillsProvider.notifier).upsert(
          providerId: widget.provider.id,
          reference: widget.reference,
          nickname: bill.consumerName ?? widget.provider.code,
          amountRs: bill.amountRs,
          dueDate: bill.dueDateParsed,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(_strings.billSaved)));
  }

  Future<void> _savePdf(FetchedBill bill) async {
    if (_savingPdf) return;
    setState(() => _savingPdf = true);
    try {
      final file = await BillPdfService.buildSlipPdf(
        provider: widget.provider,
        bill: bill,
      );
      await ref.read(vaultProvider.notifier).addFile(
            providerId: widget.provider.id,
            title:
                '${widget.provider.code} ${bill.billingMonth ?? _strings.saveBill}',
            sourcePath: file.path,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_strings.pdfSaved)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(_strings.pdfFailed)));
    } finally {
      if (mounted) setState(() => _savingPdf = false);
    }
  }

  Future<void> _share(FetchedBill bill) async {
    final lines = <String>[
      '${widget.provider.code} bill',
      if (bill.consumerName != null) bill.consumerName!,
      'Reference: ${groupDigits(widget.reference)}',
      if (bill.billingMonth != null) 'Month: ${bill.billingMonth}',
      if (bill.amountWithinDueDate != null)
        'Payable within due date: ${bill.amountWithinDueDate}',
      if (bill.dueDate != null) 'Due date: ${bill.dueDate}',
      if (bill.amountAfterDueDate != null)
        'Payable after due date: ${bill.amountAfterDueDate}',
    ];
    await Share.share(lines.join('\n'));
  }

  @override
  Widget build(BuildContext context) {
    final strings = _strings;
    final theme = Theme.of(context);
    final colors = AppColors.of(theme.brightness);
    final p = widget.provider;
    final bill = _bill;

    return Scaffold(
      appBar: AppBar(title: Text(p.code)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.nameEn, style: theme.textTheme.titleMedium),
                      Text(
                        groupDigits(widget.reference),
                        style: tabular(theme.textTheme.bodyMedium!
                            .copyWith(fontFamily: 'Sora', color: colors.muted)),
                      ),
                    ],
                  ),
                ),
                OfficialBadge(domain: Uri.parse(p.url).host, compact: true),
              ],
            ),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.brandSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline, size: 18, color: colors.brand),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_error!, style: theme.textTheme.bodyMedium),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (bill == null) _captchaCard(strings, theme, colors),
            if (bill != null) ...[
              _billSlip(bill, strings, theme, colors),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _saveBill(bill),
                      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                      label: Text(strings.saveBill),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _savingPdf ? null : () => _savePdf(bill),
                      icon: _savingPdf
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.picture_as_pdf, size: 18),
                      label: Text(strings.savePdf),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _share(bill),
                      icon: const Icon(Icons.share, size: 18),
                      label: Text(strings.share),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: _openOfficialSite,
              icon: const Icon(Icons.language, size: 18),
              label: Text(strings.openOfficialSite),
            ),
            const SizedBox(height: 12),
            Text(
              strings.disclaimerBody,
              style: theme.textTheme.bodySmall!.copyWith(color: colors.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _captchaCard(Strings strings, ThemeData theme, AppColors colors) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(strings.captchaTitle, style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            strings.captchaHint,
            style: theme.textTheme.bodySmall!.copyWith(color: colors.muted),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 64,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: colors.line),
                  ),
                  alignment: Alignment.center,
                  child: _loadingCode
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : _captchaBytes == null
                          ? Icon(Icons.image_not_supported_outlined,
                              color: colors.muted)
                          : Image.memory(_captchaBytes!,
                              height: 56, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _loadingCode ? null : _refreshCode,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(strings.refreshCode),
              ),
            ],
          ),
          if (_loadingCode) ...[
            const SizedBox(height: 8),
            Text(strings.loadingCode,
                style:
                    theme.textTheme.bodySmall!.copyWith(color: colors.muted)),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _codeController,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            style: tabular(
                theme.textTheme.titleLarge!.copyWith(fontFamily: 'Sora')),
            decoration: InputDecoration(labelText: strings.captchaLabel),
          ),
          const SizedBox(height: 16),
          Text(strings.urLabel,
              style:
                  theme.textTheme.bodySmall!.copyWith(color: colors.muted)),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'U', label: Text('U')),
              ButtonSegment(value: 'R', label: Text('R')),
            ],
            selected: {_ur},
            onSelectionChanged: (selection) =>
                setState(() => _ur = selection.first),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed:
                (_fetching || _captchaBytes == null) ? null : _submit,
            child: _fetching
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Text(strings.fetchingBill),
                    ],
                  )
                : Text(strings.getBill),
          ),
          if (_captchaBytes == null && !_loadingCode) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _loadCode,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(strings.retry),
            ),
          ],
        ],
      ),
    );
  }

  Widget _billSlip(
      FetchedBill bill, Strings strings, ThemeData theme, AppColors colors) {
    final rows = <(String, String)>[
      if (bill.consumerName != null) (strings.consumerName, bill.consumerName!),
      if (bill.address != null) ('Address', bill.address!),
      (strings.referenceLabel, groupDigits(bill.reference)),
      if (bill.customerId != null) (strings.customerId, bill.customerId!),
      if (bill.billingMonth != null)
        (strings.billingMonth, bill.billingMonth!),
      if (bill.issueDate != null) (strings.issueDate, bill.issueDate!),
      if (bill.dueDate != null) (strings.dueDate, bill.dueDate!),
      if (bill.meterNo != null) (strings.meterNo, bill.meterNo!),
      if (bill.tariff != null) (strings.tariff, bill.tariff!),
      if (bill.units != null) (strings.unitsConsumed, bill.units!),
      if (bill.currentBill != null) (strings.currentBill, bill.currentBill!),
      if (bill.arrears != null) (strings.arrears, bill.arrears!),
      if (bill.amountAfterDueDate != null)
        (strings.amountAfter, bill.amountAfterDueDate!),
      ...bill.extra.entries.map((e) => (e.key, e.value)),
    ];
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            decoration: BoxDecoration(
              color: colors.brandSoft,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(strings.amountWithin,
                    style: theme.textTheme.bodySmall!
                        .copyWith(color: colors.brand)),
                const SizedBox(height: 2),
                Text(
                  bill.amountWithinDueDate ?? '—',
                  style: tabular(theme.textTheme.headlineMedium!.copyWith(
                    fontFamily: 'Sora',
                    fontWeight: FontWeight.w700,
                    color: colors.brand,
                  )),
                ),
                if (bill.dueDate != null)
                  Text('${strings.dueDate}: ${bill.dueDate}',
                      style: theme.textTheme.bodySmall!
                          .copyWith(color: colors.muted)),
              ],
            ),
          ),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: colors.line),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: Text(rows[i].$1,
                        style: theme.textTheme.bodySmall!
                            .copyWith(color: colors.muted)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 3,
                    child: Text(
                      rows[i].$2,
                      textAlign: TextAlign.end,
                      style: tabular(theme.textTheme.bodyMedium!
                          .copyWith(fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
            child: Text(
              '${strings.billSourceNote}: ${Uri.parse(widget.provider.url).host}',
              style: theme.textTheme.bodySmall!.copyWith(color: colors.muted),
            ),
          ),
        ],
      ),
    );
  }
}
