import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../core/data/providers.dart';
import '../models/fetched_bill.dart';

/// Direct bill fetch for PITC DISCOs (LESCO…TESCO, HAZECO).
///
/// Flow, exactly like a person in a browser:
///   1. GET the official form page (bill.pitc.com.pk/company-bill),
///      keeping the session cookies.
///   2. GET the CAPTCHA image from the same session and show it in-app.
///      The USER reads and types the code — it is never solved or
///      bypassed automatically.
///   3. POST the official form (reference number + U/R + the user's
///      CAPTCHA code + the form's own hidden fields).
///   4. Parse the returned official bill page into slip fields.
///
/// The form is parsed generically (field names, hidden ASP.NET fields,
/// radio/select defaults are read from the live page), so small changes
/// on PITC's side do not break the app. Anything unexpected raises a
/// [PitcException] and the UI offers the official-site fallback.
enum PitcErrorKind {
  network,
  wrongCaptcha,
  invalidReference,
  notFound,
  parseFailed,
  server,
}

/// Which step of the official-site workflow failed. Shown on screen so
/// any failure is pinpointable from a screenshot.
enum PitcStage {
  formLoad,
  captchaLoad,
  submit,
  parse,
}

class PitcException implements Exception {
  PitcException(this.kind, [this.serverMessage, this.stage, this.detail]);

  final PitcErrorKind kind;

  /// Short message printed by the official site, when it gave one.
  final String? serverMessage;

  /// Step that failed (form load / captcha load / submit / parse).
  final PitcStage? stage;

  /// Technical detail for diagnosis, e.g. "HTTP 411".
  final String? detail;

  @override
  String toString() =>
      'PitcException($kind, stage=$stage, detail=$detail, $serverMessage)';
}

/// The official search form, as read from the live page.
class PitcForm {
  PitcForm({
    required this.action,
    required this.fields,
    required this.referenceField,
    required this.captchaField,
    required this.captchaUrl,
    this.urField,
    this.urValues = const {},
  });

  final Uri action;

  /// Default field values from the page (hidden fields, checked radios,
  /// selected options, submit button).
  final Map<String, String> fields;

  final String referenceField;
  final String captchaField;
  final Uri captchaUrl;

  /// The U (urban) / R (rural) selector field, when the form has one.
  final String? urField;

  /// Letter -> exact option value to POST. On the real PITC form
  /// (ruCodeTextBox, verified 2026-12-25) U posts as '' (empty) and
  /// R posts as 'R' — the letter is the option TEXT, not the value.
  final Map<String, String> urValues;
}

String _norm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

String _clean(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Parse the official PITC search form out of [htmlText].
/// Throws [PitcException] (parseFailed) when the expected pieces
/// (reference box, CAPTCHA box, CAPTCHA image) are not found.
PitcForm parsePitcForm(String htmlText, Uri pageUrl) {
  final doc = html_parser.parse(htmlText);
  final forms = doc.querySelectorAll('form');
  if (forms.isEmpty) {
    throw PitcException(PitcErrorKind.parseFailed, null, PitcStage.parse);
  }

  dom.Element? chosen;
  for (final form in forms) {
    final hasCaptchaImg = form.querySelectorAll('img').any(
        (img) => (img.attributes['src'] ?? '').toLowerCase().contains('captcha'));
    final hasCaptchaInput = form.querySelectorAll('input').any((input) {
      final key = _norm(
          '${input.attributes['name'] ?? ''} ${input.attributes['id'] ?? ''}');
      return key.contains('captcha');
    });
    if (hasCaptchaImg || hasCaptchaInput) {
      chosen = form;
      break;
    }
  }
  final form = chosen ?? forms.first;

  final fields = <String, String>{};
  final textInputs = <dom.Element>[];
  String? urField;
  var urValues = <String, String>{};
  String? submitName;
  var submitValue = '';
  final radioDefaults = <String, String>{};

  for (final el in form.querySelectorAll('input, select, textarea')) {
    final name = el.attributes['name'];
    if (name == null || name.isEmpty) continue;
    if (el.localName == 'select') {
      final options = el.querySelectorAll('option');
      final values = options
          .map((o) => o.attributes['value'] ?? _clean(o.text))
          .toList();
      var selected = values.isEmpty ? '' : values.first;
      for (final o in options) {
        if (o.attributes.containsKey('selected')) {
          selected = o.attributes['value'] ?? _clean(o.text);
        }
      }
      fields[name] = selected;
      // U/R selector: match on option TEXT or value. Real PITC form:
      // <option value="">U</option><option value="R">R</option>, so a
      // value-only check misses U entirely and R never gets posted.
      final byLetter = <String, String>{};
      for (final o in options) {
        final text = _clean(o.text).toUpperCase();
        final value = o.attributes['value'] ?? _clean(o.text);
        if (text == 'U' || text == 'R') byLetter[text] = value;
        final vUpper = value.trim().toUpperCase();
        if (vUpper == 'U' || vUpper == 'R') {
          byLetter.putIfAbsent(vUpper, () => value);
        }
      }
      if (byLetter.containsKey('U') && byLetter.containsKey('R')) {
        urField = name;
        urValues = byLetter;
      }
      continue;
    }
    if (el.localName == 'textarea') {
      fields[name] = el.text;
      continue;
    }
    final type = (el.attributes['type'] ?? 'text').toLowerCase();
    final value = el.attributes['value'] ?? '';
    switch (type) {
      case 'hidden':
        fields[name] = value;
        break;
      case 'radio':
        radioDefaults.putIfAbsent(name, () => value);
        if (el.attributes.containsKey('checked') ||
            _norm(value).contains('ref')) {
          radioDefaults[name] = value;
        }
        break;
      case 'checkbox':
        if (el.attributes.containsKey('checked')) fields[name] = value;
        break;
      case 'submit':
      case 'image':
        submitName ??= name;
        if (submitName == name) submitValue = value;
        break;
      case 'button':
      case 'reset':
      case 'file':
        break;
      default:
        textInputs.add(el);
    }
  }
  fields.addAll(radioDefaults);
  if (submitName != null) fields[submitName] = submitValue;

  String keyOf(dom.Element el) => _norm(
      '${el.attributes['name'] ?? ''} ${el.attributes['id'] ?? ''} '
      '${el.attributes['placeholder'] ?? ''}');

  dom.Element? captchaInput;
  dom.Element? referenceInput;
  for (final el in textInputs) {
    final key = keyOf(el);
    if (captchaInput == null &&
        (key.contains('captcha') ||
            key.contains('imagecode') ||
            key.contains('verifycode') ||
            key.contains('securitycode'))) {
      captchaInput = el;
    }
  }
  for (final el in textInputs) {
    if (identical(el, captchaInput)) continue;
    final key = keyOf(el);
    final maxLen = int.tryParse(el.attributes['maxlength'] ?? '') ?? 0;
    if (key.contains('ref') ||
        key.contains('appno') ||
        key.contains('search') ||
        key.contains('consumer') ||
        key.contains('customer') ||
        maxLen >= 10) {
      referenceInput = el;
      break;
    }
  }
  referenceInput ??=
      textInputs.where((el) => !identical(el, captchaInput))._firstOrNull;
  // A lone remaining text box that is not the reference box is the code box.
  captchaInput ??=
      textInputs.where((el) => !identical(el, referenceInput))._firstOrNull;

  String? captchaSrc;
  for (final img in form.querySelectorAll('img')) {
    final src = img.attributes['src'] ?? '';
    if (src.toLowerCase().contains('captcha')) {
      captchaSrc = src;
      break;
    }
  }
  if (referenceInput == null || captchaInput == null || captchaSrc == null) {
    throw PitcException(PitcErrorKind.parseFailed, null, PitcStage.parse);
  }

  final actionAttr = form.attributes['action'] ?? '';
  final action =
      actionAttr.isEmpty ? pageUrl : pageUrl.resolve(actionAttr);
  return PitcForm(
    action: action,
    fields: fields,
    referenceField: referenceInput.attributes['name']!,
    captchaField: captchaInput.attributes['name']!,
    captchaUrl: pageUrl.resolve(captchaSrc),
    urField: urField,
    urValues: urValues,
  );
}

/// Classify an error page/message from the official site.
PitcErrorKind classifyPitcError(String text) {
  final t = text.toLowerCase();
  if (t.contains('captcha') &&
      (t.contains('invalid') ||
          t.contains('wrong') ||
          t.contains('incorrect') ||
          t.contains('enter') ||
          t.contains('mismatch'))) {
    return PitcErrorKind.wrongCaptcha;
  }
  if (t.contains('not found') ||
      t.contains('no record') ||
      t.contains('no bill') ||
      t.contains('does not exist')) {
    return PitcErrorKind.notFound;
  }
  if (t.contains('invalid')) return PitcErrorKind.invalidReference;
  return PitcErrorKind.server;
}

/// Pull the short human message out of an error page, when present.
///
/// On the real PITC form (verified 2026-12-25) a rejected search
/// returns the same form with the message in
/// `<div id="ua" class="mb-3 color-red">Invalid CAPTCHA code…</div>`.
/// The hidden ASP.NET validator spans ("Given Ref/App No is invalid",
/// "CAPTCHA is required", display:none) are always in the page and
/// must NOT be mistaken for the server's answer.
String? extractServerMessage(String htmlText) {
  final doc = html_parser.parse(htmlText);
  for (final el in doc.querySelectorAll('#ua, .color-red, .alert')) {
    final style = (el.attributes['style'] ?? '').toLowerCase();
    if (style.contains('display:none') || style.contains('display: none')) {
      continue;
    }
    final msg = _clean(el.text);
    if (msg.length >= 8 && msg.length <= 200) return msg;
  }
  final text = doc.body?.text ?? '';
  for (final rawLine in text.split(RegExp(r'[\n\r]+'))) {
    final line = _clean(rawLine);
    final lower = line.toLowerCase();
    if (line == 'Given Ref/App No is invalid' ||
        line == 'CAPTCHA is required') {
      continue; // hidden validator text, always present on the form
    }
    if (line.length >= 8 &&
        line.length <= 160 &&
        (lower.contains('invalid') ||
            lower.contains('not found') ||
            lower.contains('captcha') ||
            lower.contains('no record'))) {
      return line;
    }
  }
  return null;
}

/// Parse the official bill page into slip fields. Only labelled values
/// actually present on the page are returned.
FetchedBill parseFetchedBill(
  String htmlText, {
  required String providerId,
  required String reference,
}) {
  final doc = html_parser.parse(htmlText);
  final pairs = <String, String>{};
  final order = <String>[];

  void addPair(String label, String value) {
    final l = _clean(label).replaceAll(RegExp(r'[:：]+$'), '');
    final v = _clean(value);
    if (l.isEmpty || v.isEmpty || l.length > 60 || v.length > 220) return;
    if (!RegExp(r'[A-Za-z]').hasMatch(l)) return;
    if (l == v) return;
    final key = _norm(l);
    if (key.isEmpty || pairs.containsKey(key)) return;
    pairs[key] = v;
    order.add(key);
    // Keep the readable label for the "extra rows" section.
    pairs['label:$key'] = l;
  }

  for (final row in doc.querySelectorAll('tr')) {
    final cells = row
        .querySelectorAll('td, th')
        .map((c) => _clean(c.text))
        .where((c) => c.isNotEmpty)
        .toList();
    for (var i = 0; i + 1 < cells.length; i += 2) {
      addPair(cells[i], cells[i + 1]);
    }
    if (cells.length >= 2) addPair(cells.first, cells[1]);
  }
  final bodyText = doc.body?.text ?? '';
  for (final line in bodyText.split(RegExp(r'[\n\r]+'))) {
    final idx = line.indexOf(':');
    if (idx > 2 && idx < 60) {
      addPair(line.substring(0, idx), line.substring(idx + 1));
    }
  }

  final used = <String>{};
  String? find(List<String> aliases) {
    for (final alias in aliases) {
      final key = _norm(alias);
      if (pairs.containsKey(key)) {
        used.add(key);
        return pairs[key];
      }
    }
    for (final key in order) {
      for (final alias in aliases) {
        if (key.contains(_norm(alias))) {
          used.add(key);
          return pairs[key];
        }
      }
    }
    return null;
  }

  final nameAddress = find(['Name & Address', 'Name and Address', 'Consumer Name', 'Name']);
  final bill = FetchedBill(
    providerId: providerId,
    reference: reference,
    consumerName: nameAddress,
    address: find(['Address']),
    customerId: find(['Customer ID', 'Customer Id']),
    billingMonth: find(['Billing Month', 'Bill Month', 'Month']),
    issueDate: find(['Issue Date', 'Bill Issue Date']),
    dueDate: find(['Due Date']),
    readingDate: find(['Reading Date', 'Meter Reading Date']),
    meterNo: find(['Meter No', 'Meter Number']),
    tariff: find(['Tariff']),
    units: find(['Units Consumed', 'Units', 'Consumption']),
    currentBill: find(['Current Bill']),
    arrears: find(['Arrears', 'Arrear']),
    amountWithinDueDate: find([
      'Payable Within Due Date',
      'Amount Payable Within Due Date',
      'Total Payable Within Due Date',
      'Payable within due date',
      'Amount Payable',
      'Total Amount Payable',
    ]),
    amountAfterDueDate: find([
      'Payable After Due Date',
      'Amount Payable After Due Date',
      'Total Payable After Due Date',
      'Payable after due date',
    ]),
    extra: {
      for (final key in order)
        if (!used.contains(key) &&
            !key.contains('captcha') &&
            pairs[key]!.length <= 80)
          pairs['label:$key'] ?? key: pairs[key]!,
    },
  );
  // Cap the extra rows so the slip stays readable.
  if (bill.extra.length <= 12) return bill;
  return FetchedBill(
    providerId: bill.providerId,
    reference: bill.reference,
    consumerName: bill.consumerName,
    address: bill.address,
    customerId: bill.customerId,
    billingMonth: bill.billingMonth,
    issueDate: bill.issueDate,
    dueDate: bill.dueDate,
    readingDate: bill.readingDate,
    meterNo: bill.meterNo,
    tariff: bill.tariff,
    units: bill.units,
    currentBill: bill.currentBill,
    arrears: bill.arrears,
    amountWithinDueDate: bill.amountWithinDueDate,
    amountAfterDueDate: bill.amountAfterDueDate,
    extra: Map.fromEntries(bill.extra.entries.take(12)),
  );
}

/// One direct-fetch session against a PITC DISCO page.
class PitcBillSession {
  PitcBillSession(this.provider);

  final BillProvider provider;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20);
  final Map<String, String> _cookies = {};

  PitcForm? _form;
  Uri? _pageUrl;

  static const _userAgent =
      'Mozilla/5.0 (Linux; Android 13; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  bool _hostAllowed(Uri uri) =>
      uri.host == 'bill.pitc.com.pk' || uri.host.endsWith('.pitc.com.pk');

  Future<(int, Uint8List, Uri)> _request(
    String method,
    Uri url, {
    Map<String, String>? formBody,
    Uri? referer,
    PitcStage stage = PitcStage.formLoad,
  }) async {
    var current = url;
    var currentMethod = method;
    Map<String, String>? currentBody = formBody;
    for (var hop = 0; hop < 6; hop++) {
      if (!_hostAllowed(current)) {
        throw PitcException(PitcErrorKind.parseFailed, null, PitcStage.parse);
      }
      final HttpClientRequest request;
      try {
        request = await (currentMethod == 'POST'
                ? _client.postUrl(current)
                : _client.getUrl(current))
            .timeout(const Duration(seconds: 30));
      } on TimeoutException {
        throw PitcException(PitcErrorKind.network, null, stage);
      } on SocketException {
        throw PitcException(PitcErrorKind.network, null, stage);
      }
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      request.headers.set(HttpHeaders.acceptHeader,
          'text/html,application/xhtml+xml,image/*,*/*;q=0.8');
      request.headers.set(HttpHeaders.acceptLanguageHeader, 'en-US,en;q=0.9');
      if (referer != null) {
        request.headers.set(HttpHeaders.refererHeader, referer.toString());
      }
      if (_cookies.isNotEmpty) {
        request.headers.set(HttpHeaders.cookieHeader,
            _cookies.entries.map((e) => '${e.key}=${e.value}').join('; '));
      }
      if (currentBody != null) {
        final encoded = Uri(queryParameters: currentBody).query;
        final bodyBytes = utf8.encode(encoded);
        request.headers.contentType =
            ContentType('application', 'x-www-form-urlencoded');
        // Browsers always send Content-Length. Without it Dart uses
        // chunked transfer encoding, which ASP.NET/IIS form posts can
        // reject (e.g. HTTP 411) — send it exactly like a browser.
        request.contentLength = bodyBytes.length;
        request.headers.set('Origin',
            '${current.scheme}://${current.host}');
        request.add(bodyBytes);
      }
      final HttpClientResponse response;
      try {
        response = await request.close().timeout(const Duration(seconds: 30));
      } on TimeoutException {
        throw PitcException(PitcErrorKind.network, null, stage);
      } on SocketException {
        throw PitcException(PitcErrorKind.network, null, stage);
      }
      for (final cookie in response.cookies) {
        if (cookie.value.isEmpty) {
          _cookies.remove(cookie.name);
        } else {
          _cookies[cookie.name] = cookie.value;
        }
      }
      final bytes = await response
          .fold<BytesBuilder>(BytesBuilder(), (b, chunk) => b..add(chunk))
          .timeout(const Duration(seconds: 30))
          .then((b) => b.takeBytes());
      final status = response.statusCode;
      if (status >= 300 && status < 400) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null) return (status, bytes, current);
        referer = current;
        current = current.resolve(location);
        currentMethod = 'GET';
        currentBody = null;
        continue;
      }
      return (status, bytes, current);
    }
    throw PitcException(
        PitcErrorKind.server, null, stage, 'too many redirects');
  }

  String _decode(Uint8List bytes) =>
      utf8.decode(bytes, allowMalformed: true);

  /// Load the official form + CAPTCHA image. Returns the image bytes.
  Future<Uint8List> start() async {
    final pageUrl = Uri.parse(provider.url);
    final (status, bytes, finalUrl) =
        await _request('GET', pageUrl, stage: PitcStage.formLoad);
    if (status != 200) {
      throw PitcException(
          PitcErrorKind.server, null, PitcStage.formLoad, 'HTTP $status');
    }
    _pageUrl = finalUrl;
    _form = parsePitcForm(_decode(bytes), finalUrl);
    return _fetchCaptcha(_form!.captchaUrl);
  }

  Future<Uint8List> _fetchCaptcha(Uri url) async {
    // The captcha handler occasionally stalls (observed a 30s timeout
    // on 2026-12-25 while the form loaded in ~1s). One retry with a
    // fresh cache-buster, same session, before giving up.
    for (var attempt = 0; attempt < 2; attempt++) {
      final target = attempt == 0
          ? url
          : url.replace(queryParameters: {
              ...url.queryParameters,
              't': DateTime.now().millisecondsSinceEpoch.toString(),
            });
      try {
        final (status, bytes, _) = await _request('GET', target,
            referer: _pageUrl, stage: PitcStage.captchaLoad);
        if (status == 200 && bytes.isNotEmpty) return bytes;
        if (attempt == 1) {
          throw PitcException(PitcErrorKind.server, null,
              PitcStage.captchaLoad, 'HTTP $status');
        }
      } on PitcException {
        if (attempt == 1) rethrow;
      }
    }
    throw PitcException(PitcErrorKind.server, null, PitcStage.captchaLoad);
  }

  /// A fresh CAPTCHA image in the same session (code changed/expired).
  Future<Uint8List> refreshCaptcha() async {
    final form = _form;
    if (form == null) return start();
    final base = form.captchaUrl;
    final params = Map<String, String>.from(base.queryParameters);
    params['t'] = DateTime.now().millisecondsSinceEpoch.toString();
    return _fetchCaptcha(base.replace(queryParameters: params));
  }

  /// Whether the official form asks for the U/R letter.
  bool get needsUr => _form?.urField != null;

  /// Submit the official form with the user's CAPTCHA [code].
  Future<FetchedBill> submit({
    required String reference,
    required String code,
    String ur = 'U',
  }) async {
    final form = _form;
    if (form == null) {
      throw PitcException(
          PitcErrorKind.parseFailed, null, PitcStage.submit, 'no form');
    }
    final fields = Map<String, String>.from(form.fields);
    // Digits only — the official validator is ^\d{10,14}$.
    fields[form.referenceField] =
        reference.replaceAll(RegExp(r'[^0-9]'), '');
    fields[form.captchaField] = code.trim();
    final urField = form.urField;
    if (urField != null) {
      // Exact option value for the letter: real PITC posts U as ''
      // and R as 'R' (verified 2026-12-25).
      fields[urField] = form.urValues[ur.toUpperCase()] ?? ur;
    }
    final (status, bytes, finalUrl) = await _request(
      'POST',
      form.action,
      formBody: fields,
      referer: _pageUrl,
      stage: PitcStage.submit,
    );
    if (status != 200) {
      throw PitcException(
          PitcErrorKind.server, null, PitcStage.submit, 'HTTP $status');
    }
    final htmlText = _decode(bytes);

    final bill = parseFetchedBill(htmlText,
        providerId: provider.id, reference: reference);
    final looksLikeBill = bill.hasBillData &&
        (bill.amountWithinDueDate != null || bill.dueDate != null);
    if (looksLikeBill) return bill;

    // Not a bill page: work out what the official site said. A fresh
    // form in the reply means the search was rejected (usually the code).
    final message = extractServerMessage(htmlText);
    var kind = classifyPitcError(message ?? htmlText);
    if (kind == PitcErrorKind.server && htmlText.toLowerCase().contains('captcha')) {
      kind = PitcErrorKind.wrongCaptcha;
    }
    // Refresh the stored form so the next attempt uses fresh hidden
    // fields + a new CAPTCHA from the same session.
    try {
      _form = parsePitcForm(htmlText, finalUrl);
      _pageUrl = finalUrl;
    } catch (_) {
      // Keep the old form; refreshCaptcha() will still work.
    }
    throw PitcException(kind, message, PitcStage.submit);
  }

  void dispose() => _client.close(force: true);
}

extension<T> on Iterable<T> {
  T? get _firstOrNull => isEmpty ? null : first;
}
