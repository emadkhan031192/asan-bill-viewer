import 'package:asan_bill_viewer/core/data/providers.dart';
import 'package:asan_bill_viewer/services/pitc_bill_service.dart';
import 'package:flutter_test/flutter_test.dart';

// Fixtures: _realFormHtml/_realErrorHtml reproduce the REAL PITC form
// structure inspected live on 2026-12-25 (field names/values; token
// values replaced with dummies). _billHtml is synthetic — no real bill
// was fetched for these tests.
const _realFormHtml = '''
<html><body>
<form method="post" action="./pescobill" id="SubmitForm"
      onsubmit="javascript:return WebForm_OnSubmit();">
  <input type="hidden" name="__LASTFOCUS" id="__LASTFOCUS" value="" />
  <input type="hidden" name="__EVENTTARGET" id="__EVENTTARGET" value="" />
  <input type="hidden" name="__EVENTARGUMENT" id="__EVENTARGUMENT" value="" />
  <input type="hidden" name="__VIEWSTATE" id="__VIEWSTATE" value="DUMMYVIEWSTATE" />
  <input type="hidden" name="__VIEWSTATEGENERATOR" id="__VIEWSTATEGENERATOR" value="2CDA38AB" />
  <input type="hidden" name="__EVENTVALIDATION" id="__EVENTVALIDATION" value="DUMMYEVENTVALIDATION" />
  <input type="radio" name="rbSearchByList" id="rbSearchByList_0" value="refno" checked="checked" />
  <input type="radio" name="rbSearchByList" id="rbSearchByList_1" value="appno"
         onclick="javascript:setTimeout('__doPostBack(\\'rbSearchByList\$1\\',\\'\\')', 0)" />
  <input type="text" name="searchTextBox" id="searchTextBox" maxlength="14"
         placeholder="Enter 14-digit valid reference no" />
  <select name="ruCodeTextBox" id="ruCodeTextBox">
    <option value="">U</option>
    <option value="R">R</option>
  </select>
  <input type="hidden" name="__RequestVerificationToken" value="DUMMYTOKEN" />
  <span id="RegularExpressionValidator2" style="color:Red;display:none;">Given Ref/App No is invalid</span>
  <img src="/CaptchaImageHandler.ashx?t=0123456789abcdef0123456789abcdef" id="captchaImage" alt="CAPTCHA Image" />
  <button type="button" id="refreshCaptcha"></button>
  <input type="text" name="captchaInput" id="captchaInput" maxlength="4"
         placeholder="Enter CAPTCHA code" />
  <span id="captchaValidator" style="color:Red;display:none;">CAPTCHA is required</span>
  <input type="submit" name="btnSearch" id="btnSearch" value="Search" />
</form>
</body></html>
''';

// Real rejected-search response shape (wrong captcha, observed live
// 2026-12-25): same form, message in div#ua.color-red.
const _realErrorHtml = '''
<html><body>
<form method="post" action="./pescobill" id="SubmitForm">
  <span id="RegularExpressionValidator2" class="mb-3" style="color:Red;display:none;">Given Ref/App No is invalid</span>
  <div id="ua" class="mb-3 color-red">Invalid CAPTCHA code. Please try again.</div>
  <input type="text" name="searchTextBox" id="searchTextBox" maxlength="14" />
  <img src="/CaptchaImageHandler.ashx?t=fedcba9876543210fedcba9876543210" id="captchaImage" alt="CAPTCHA Image" />
  <input type="text" name="captchaInput" id="captchaInput" maxlength="4" />
  <span id="captchaValidator" style="color:Red;display:none;">CAPTCHA is required</span>
  <input type="submit" name="btnSearch" id="btnSearch" value="Search" />
</form>
</body></html>
''';
const _formHtml = '''
<html><body>
<form method="post" action="./pescobill" id="form1">
  <input type="hidden" name="__VIEWSTATE" value="abc123" />
  <input type="hidden" name="__EVENTVALIDATION" value="xyz789" />
  <label><input type="radio" name="rblSearchBy" value="RefNo" checked="checked" /> Reference No</label>
  <label><input type="radio" name="rblSearchBy" value="CustomerID" /> Customer ID</label>
  <input name="txtSearchTextBox" type="text" maxlength="14" id="txtSearchTextBox" />
  <select name="ddlUR" id="ddlUR">
    <option selected="selected" value="U">U</option>
    <option value="R">R</option>
  </select>
  <span>Enter the code from the image</span>
  <input name="txtCaptcha" type="text" id="txtCaptcha" />
  <img id="imgCaptcha" src="CaptchaImageHandler.ashx?t=deadbeef" alt="CAPTCHA Image" />
  <input type="submit" name="btnSearch" value="Search" id="btnSearch" />
</form>
</body></html>
''';

const _billHtml = '''
<html><body>
<table>
  <tr><td>Name &amp; Address</td><td>MUHAMMAD EXAMPLE HOUSE 1 MARDAN</td>
      <td>Reference No</td><td>26123456789012</td></tr>
  <tr><td>Customer ID</td><td>1234567890</td>
      <td>Billing Month</td><td>Dec 2026</td></tr>
  <tr><td>Issue Date</td><td>10-Dec-2026</td>
      <td>Due Date</td><td>24-Dec-2026</td></tr>
  <tr><td>Meter No</td><td>1234567</td>
      <td>Tariff</td><td>A-1a</td></tr>
  <tr><td>Units Consumed</td><td>215</td>
      <td>Arrears</td><td>0</td></tr>
  <tr><td>Current Bill</td><td>6,450</td>
      <td>Payable Within Due Date</td><td>6,450</td></tr>
  <tr><td>Payable After Due Date</td><td>7,095</td>
      <td>Division</td><td>Mardan</td></tr>
</table>
</body></html>
''';

void main() {
  group('parsePitcForm', () {
    test('extracts fields, hidden values, U/R and captcha image', () {
      final form = parsePitcForm(
          _formHtml, Uri.parse('https://bill.pitc.com.pk/pescobill'));
      expect(form.action.toString(), 'https://bill.pitc.com.pk/pescobill');
      expect(form.referenceField, 'txtSearchTextBox');
      expect(form.captchaField, 'txtCaptcha');
      expect(form.captchaUrl.host, 'bill.pitc.com.pk');
      expect(form.captchaUrl.path, '/CaptchaImageHandler.ashx');
      expect(form.fields['__VIEWSTATE'], 'abc123');
      expect(form.fields['__EVENTVALIDATION'], 'xyz789');
      expect(form.fields['rblSearchBy'], 'RefNo');
      expect(form.fields['btnSearch'], 'Search');
      expect(form.urField, 'ddlUR');
      expect(form.fields['ddlUR'], 'U');
    });

    test('real PITC form: exact fields, U posts empty, R posts R', () {
      final form = parsePitcForm(
          _realFormHtml, Uri.parse('https://bill.pitc.com.pk/pescobill'));
      expect(form.action.toString(), 'https://bill.pitc.com.pk/pescobill');
      expect(form.referenceField, 'searchTextBox');
      expect(form.captchaField, 'captchaInput');
      expect(form.captchaUrl.path, '/CaptchaImageHandler.ashx');
      expect(form.fields['__VIEWSTATE'], 'DUMMYVIEWSTATE');
      expect(form.fields['__EVENTVALIDATION'], 'DUMMYEVENTVALIDATION');
      expect(form.fields['__RequestVerificationToken'], 'DUMMYTOKEN');
      expect(form.fields['rbSearchByList'], 'refno');
      expect(form.fields['btnSearch'], 'Search');
      expect(form.urField, 'ruCodeTextBox');
      expect(form.urValues['U'], '');
      expect(form.urValues['R'], 'R');
      expect(form.fields['ruCodeTextBox'], '');
    });

    test('real error page: message from div#ua, not hidden validators', () {
      final message = extractServerMessage(_realErrorHtml);
      expect(message, 'Invalid CAPTCHA code. Please try again.');
      expect(classifyPitcError(message!), PitcErrorKind.wrongCaptcha);
    });

    test('throws parseFailed when captcha pieces are missing', () {
      expect(
        () => parsePitcForm('<html><body><form><input name="x" /></form></body></html>',
            Uri.parse('https://bill.pitc.com.pk/pescobill')),
        throwsA(isA<PitcException>()
            .having((e) => e.kind, 'kind', PitcErrorKind.parseFailed)),
      );
    });
  });

  group('parseFetchedBill', () {
    test('extracts labelled bill fields', () {
      final bill = parseFetchedBill(_billHtml,
          providerId: 'pesco', reference: '26123456789012');
      expect(bill.consumerName, contains('MUHAMMAD EXAMPLE'));
      expect(bill.customerId, '1234567890');
      expect(bill.billingMonth, 'Dec 2026');
      expect(bill.issueDate, '10-Dec-2026');
      expect(bill.dueDate, '24-Dec-2026');
      expect(bill.dueDateParsed, DateTime(2026, 12, 24));
      expect(bill.units, '215');
      expect(bill.amountWithinDueDate, '6,450');
      expect(bill.amountAfterDueDate, '7,095');
      expect(bill.amountRs, 6450);
      expect(bill.hasBillData, isTrue);
      expect(bill.extra['Division'], 'Mardan');
    });

    test('error page yields no bill data', () {
      final bill = parseFetchedBill(
        '<html><body><p>Invalid captcha code. Please try again.</p></body></html>',
        providerId: 'pesco',
        reference: '26123456789012',
      );
      expect(bill.amountWithinDueDate, isNull);
      expect(bill.dueDate, isNull);
    });
  });

  group('classifyPitcError', () {
    test('wrong captcha', () {
      expect(classifyPitcError('Invalid captcha code'),
          PitcErrorKind.wrongCaptcha);
    });
    test('not found', () {
      expect(classifyPitcError('Bill not found for this reference'),
          PitcErrorKind.notFound);
    });
    test('invalid reference', () {
      expect(classifyPitcError('Given Ref/App No is invalid'),
          PitcErrorKind.invalidReference);
    });
  });

  group('providers', () {
    test('all PITC DISCOs incl. HAZECO use direct fetch', () {
      final direct = kProviders.where((p) => p.directFetch).toList();
      expect(direct.length, 11);
      expect(direct.map((p) => p.id), contains('hazeco'));
      expect(direct.map((p) => p.id), contains('pesco'));
      for (final p in direct) {
        expect(Uri.parse(p.url).host, 'bill.pitc.com.pk');
      }
    });

    test('fixed KE and SNGPL urls', () {
      expect(providerById('kelectric')!.url,
          'https://www.ke.com.pk/bills-e-payments');
      expect(providerById('sngpl')!.url, 'https://www.sngpl.com.pk');
      expect(providerById('kelectric')!.directFetch, isFalse);
      expect(providerById('sngpl')!.directFetch, isFalse);
    });
  });
}
