import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wattwise/models/wattwise_types.dart';
import 'package:wattwise/services/pitc_bill_client.dart';
import 'package:wattwise/widgets/pitc_captcha_dialog.dart';

// Valid 1x1 PNG images for decoding in tests (red vs blue pixel).
final Uint8List _pngBytesA = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);
final Uint8List _pngBytesB = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkWPjfDwAEfQHzpJ5bAAAAAElFTkSuQmCC',
);

String _pitcFormHtml({
  required String viewState,
  required String token,
  required String captchaSrc,
  String errorText = '',
}) {
  return '''
<!DOCTYPE html>
<html>
  <body>
    <form method="post" action="./lescobill" id="SubmitForm">
      <input type="hidden" name="__LASTFOCUS" id="__LASTFOCUS" value="" />
      <input type="hidden" name="__EVENTTARGET" id="__EVENTTARGET" value="" />
      <input type="hidden" name="__EVENTARGUMENT" id="__EVENTARGUMENT" value="" />
      <input type="hidden" name="__VIEWSTATE" id="__VIEWSTATE" value="$viewState" />
      <input type="hidden" name="__VIEWSTATEGENERATOR" id="__VIEWSTATEGENERATOR" value="2CDA38AB" />
      <input type="hidden" name="__EVENTVALIDATION" id="__EVENTVALIDATION" value="EV_VAL" />
      <input name="searchTextBox" type="text" maxlength="14" id="searchTextBox" />
      <input name="__RequestVerificationToken" type="hidden" value="$token" />
      <div id="ua" class="mb-3 color-red">$errorText</div>
      <img id="captchaImage" src="$captchaSrc" alt="CAPTCHA Image" width="200" height="60" />
      <input name="captchaInput" type="text" maxlength="4" id="captchaInput" />
      <span id="captchaValidator" style="color:Red;display:none;">CAPTCHA is required</span>
      <input type="submit" name="btnSearch" value="Search" id="btnSearch" />
    </form>
  </body>
</html>
''';
}

const String _billResultHtml = '''
<!DOCTYPE html>
<html>
  <body>
    <table>
      <tr><td>REFERENCE NO </td><td> 12345678901234</td></tr>
      <tr><td>CONSUMER ID </td><td> 99887766</td></tr>
      <tr><td>BILL MONTH </td><td> AUG 26</td></tr>
      <tr><td>READING DATE </td><td> 21 AUG 2026</td></tr>
      <tr><td>DUE DATE </td><td> 04 SEP 2026</td></tr>
      <tr><td>PREVIOUS READING </td><td> 15400</td></tr>
      <tr><td>PRESENT READING </td><td> 15850</td></tr>
      <tr><td>UNITS BILLED </td><td> 450</td></tr>
      <tr><td>PAYABLE WITHIN DUE DATE </td><td> 18500</td></tr>
    </table>
  </body>
</html>
''';

void main() {
  group('PitcBillSession', () {
    test('startPitcBillSession parses form, merges cookies, and loads CAPTCHA',
        () async {
      String? captchaRequestCookie;
      final client = MockClient((request) async {
        if (request.url.path == '/lescobill' && request.method == 'GET') {
          return http.Response(
            _pitcFormHtml(
              viewState: 'VS_1',
              token: 'TOK_1',
              captchaSrc: '/CaptchaImageHandler.ashx?t=abc123',
            ),
            200,
            headers: {
              'content-type': 'text/html; charset=utf-8',
              'set-cookie':
                  'ASP.NET_SessionId=sess123; path=/; HttpOnly, __RequestVerificationToken=cookieTok1; path=/; HttpOnly',
            },
          );
        }
        if (request.url.path == '/CaptchaImageHandler.ashx') {
          captchaRequestCookie = request.headers['cookie'];
          expect(request.url.queryParameters['t'], equals('abc123'));
          return http.Response.bytes(
            _pngBytesA,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response('Not found', 404);
      });

      final session = await startPitcBillSession(
        '12345678901234',
        'LESCO',
        meterId: 'm-1',
        client: client,
      );

      expect(session.requiresCaptcha, isTrue);
      expect(session.captchaMaxLength, equals(4));
      expect(session.captchaImageBytes, equals(_pngBytesA));
      expect(session.hiddenFieldsForTest['__VIEWSTATE'], equals('VS_1'));
      expect(session.hiddenFieldsForTest['__RequestVerificationToken'],
          equals('TOK_1'));
      expect(captchaRequestCookie, contains('ASP.NET_SessionId=sess123'));
      expect(captchaRequestCookie,
          contains('__RequestVerificationToken=cookieTok1'));
      session.close();
    });

    test('submit sends form + CAPTCHA + cookies, follows 302, and parses bill',
        () async {
      String? postCookie;
      String? postBody;
      String? redirectCookie;

      final client = MockClient((request) async {
        if (request.url.path == '/lescobill' && request.method == 'GET') {
          return http.Response(
            _pitcFormHtml(
              viewState: 'VS_1',
              token: 'TOK_1',
              captchaSrc: '/CaptchaImageHandler.ashx?t=first',
            ),
            200,
            headers: {
              'content-type': 'text/html',
              'set-cookie':
                  'ASP.NET_SessionId=sess123; path=/, __RequestVerificationToken=cookieTok1; path=/',
            },
          );
        }
        if (request.url.path == '/CaptchaImageHandler.ashx') {
          return http.Response.bytes(
            _pngBytesA,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (request.url.path == '/lescobill' && request.method == 'POST') {
          postCookie = request.headers['cookie'];
          postBody = request.body;
          return http.Response(
            '',
            302,
            headers: {
              'location': '/gbill.aspx?refno=12345678901234',
              'set-cookie': 'billAuth=xyz; path=/',
            },
          );
        }
        if (request.url.path == '/gbill.aspx' && request.method == 'GET') {
          redirectCookie = request.headers['cookie'];
          return http.Response(
            _billResultHtml,
            200,
            headers: {'content-type': 'text/html'},
          );
        }
        return http.Response('Unexpected ${request.url}', 404);
      });

      final session = await startPitcBillSession(
        '1234-5678-9012-34',
        'LESCO',
        meterId: 'm-1',
        client: client,
      );

      final bill = await session.submit(captchaCode: '4829');

      expect(postCookie, contains('ASP.NET_SessionId=sess123'));
      expect(postCookie, contains('__RequestVerificationToken=cookieTok1'));
      expect(postBody, contains('captchaInput=4829'));
      expect(postBody, contains('__RequestVerificationToken=TOK_1'));
      expect(postBody, contains('searchTextBox=12345678901234'));
      expect(redirectCookie, contains('ASP.NET_SessionId=sess123'));
      expect(redirectCookie, contains('__RequestVerificationToken=cookieTok1'));
      expect(redirectCookie, contains('billAuth=xyz'));

      expect(bill.meterId, equals('m-1'));
      expect(bill.company, equals('LESCO'));
      expect(bill.previousReading, equals(15400));
      expect(bill.currentReading, equals(15850));
      expect(bill.unitsBilled, equals(450));
      expect(bill.amountPkr, equals(18500));
      expect(bill.readingDate, equals('2026-08-21'));
      expect(bill.dueDate, equals('2026-09-04'));
      session.close();
    });

    test(
        'failed CAPTCHA POST refreshes hidden fields and image and succeeds on retry',
        () async {
      int postAttempt = 0;
      String? secondPostBody;

      final client = MockClient((request) async {
        if (request.url.path == '/lescobill' && request.method == 'GET') {
          return http.Response(
            _pitcFormHtml(
              viewState: 'VS_OLD',
              token: 'TOK_OLD',
              captchaSrc: '/CaptchaImageHandler.ashx?t=img1',
            ),
            200,
            headers: {
              'content-type': 'text/html',
              'set-cookie': 'ASP.NET_SessionId=s1; path=/',
            },
          );
        }
        if (request.url.path == '/CaptchaImageHandler.ashx') {
          final isSecond = request.url.queryParameters['t'] == 'img2';
          return http.Response.bytes(
            isSecond ? _pngBytesB : _pngBytesA,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (request.url.path == '/lescobill' && request.method == 'POST') {
          postAttempt++;
          if (postAttempt == 1) {
            return http.Response(
              _pitcFormHtml(
                viewState: 'VS_NEW',
                token: 'TOK_NEW',
                captchaSrc: '/CaptchaImageHandler.ashx?t=img2',
                errorText: 'Invalid CAPTCHA code. Please try again.',
              ),
              200,
              headers: {'content-type': 'text/html'},
            );
          }
          secondPostBody = request.body;
          return http.Response(
            _billResultHtml,
            200,
            headers: {'content-type': 'text/html'},
          );
        }
        return http.Response('Unexpected', 404);
      });

      final session = await startPitcBillSession(
        '12345678901234',
        'LESCO',
        meterId: 'm-1',
        client: client,
      );
      expect(session.captchaImageBytes, equals(_pngBytesA));

      await expectLater(
        () => session.submit(captchaCode: '0000'),
        throwsA(
          isA<PitcCaptchaException>().having(
            (e) => e.message,
            'message',
            equals('Invalid CAPTCHA code. Please try again.'),
          ),
        ),
      );

      expect(session.hiddenFieldsForTest['__VIEWSTATE'], equals('VS_NEW'));
      expect(session.hiddenFieldsForTest['__RequestVerificationToken'],
          equals('TOK_NEW'));
      expect(session.captchaImageBytes, equals(_pngBytesB));

      final bill = await session.submit(captchaCode: '7741');
      expect(secondPostBody, contains('__VIEWSTATE=VS_NEW'));
      expect(secondPostBody, contains('__RequestVerificationToken=TOK_NEW'));
      expect(secondPostBody, contains('captchaInput=7741'));
      expect(bill.unitsBilled, equals(450));
      session.close();
    });

    test('refreshCaptcha fetches a fresh image with session cookies', () async {
      String? refreshUrl;
      String? refreshCookie;
      int imgCount = 0;

      final client = MockClient((request) async {
        if (request.url.path == '/lescobill' && request.method == 'GET') {
          return http.Response(
            _pitcFormHtml(
              viewState: 'VS_1',
              token: 'TOK_1',
              captchaSrc: '/CaptchaImageHandler.ashx?t=initial',
            ),
            200,
            headers: {
              'content-type': 'text/html',
              'set-cookie':
                  'ASP.NET_SessionId=sess99; path=/, __RequestVerificationToken=tok99; path=/',
            },
          );
        }
        if (request.url.path == '/CaptchaImageHandler.ashx') {
          imgCount++;
          if (imgCount == 2) {
            refreshUrl = request.url.toString();
            refreshCookie = request.headers['cookie'];
            return http.Response.bytes(
              _pngBytesB,
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          return http.Response.bytes(
            _pngBytesA,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        return http.Response('Unexpected', 404);
      });

      final session = await startPitcBillSession(
        '12345678901234',
        'LESCO',
        client: client,
      );
      expect(session.captchaImageBytes, equals(_pngBytesA));

      final refreshed = await session.refreshCaptcha();
      expect(refreshed, equals(_pngBytesB));
      expect(session.captchaImageBytes, equals(_pngBytesB));
      expect(refreshUrl, contains('/CaptchaImageHandler.ashx?t='));
      expect(refreshUrl, isNot(contains('t=initial')));
      expect(refreshCookie, contains('ASP.NET_SessionId=sess99'));
      expect(refreshCookie, contains('__RequestVerificationToken=tok99'));
      session.close();
    });
  });

  group('showPitcCaptchaBillDialog', () {
    testWidgets('renders CAPTCHA image and returns parsed BillInfo on submit',
        (WidgetTester tester) async {
      final meter = Meter(
        id: 'meter-1',
        nickname: 'Home',
        company: 'LESCO',
        referenceNumber: '12345678901234',
        createdAt: '2026-07-01T00:00:00Z',
        readingDay: 20,
      );

      String? submittedBody;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/lescobill' && request.method == 'GET') {
          return http.Response(
            _pitcFormHtml(
              viewState: 'VS_UI',
              token: 'TOK_UI',
              captchaSrc: '/CaptchaImageHandler.ashx?t=ui1',
            ),
            200,
            headers: {
              'content-type': 'text/html',
              'set-cookie': 'ASP.NET_SessionId=ui_sess; path=/',
            },
          );
        }
        if (request.url.path == '/CaptchaImageHandler.ashx') {
          return http.Response.bytes(
            _pngBytesA,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (request.url.path == '/lescobill' && request.method == 'POST') {
          submittedBody = request.body;
          return http.Response(
            _billResultHtml,
            200,
            headers: {'content-type': 'text/html'},
          );
        }
        return http.Response('Not found', 404);
      });

      BillInfo? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  result = await showPitcCaptchaBillDialog(
                    context,
                    meter: meter,
                    sessionStarter: (ref, company, {meterId = 'temp'}) =>
                        startPitcBillSession(
                      ref,
                      company,
                      meterId: meterId,
                      client: mockClient,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Verify CAPTCHA'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);

      await tester.enterText(find.byType(TextField), '5932');
      await tester.tap(find.text('Fetch Bill'));
      await tester.pumpAndSettle();

      expect(submittedBody, contains('captchaInput=5932'));
      expect(result, isNotNull);
      expect(result!.currentReading, equals(15850));
      expect(result!.previousReading, equals(15400));
      expect(result!.unitsBilled, equals(450));
    });
  });
}
