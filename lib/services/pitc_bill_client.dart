import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import '../models/wattwise_types.dart';
import 'pitc_bill_parser.dart';

const String pitcBaseUrl = 'https://bill.pitc.com.pk';

const Map<String, String> pitcProviderSlugs = {
  'LESCO': 'lescobill',
  'IESCO': 'iescobill',
  'GEPCO': 'gepcobill',
  'FESCO': 'fescobill',
  'MEPCO': 'mepcobill',
  'PESCO': 'pescobill',
  'HESCO': 'hescobill',
  'SEPCO': 'sepcobill',
  'QESCO': 'qescobill',
  'TESCO': 'tescobill',
};

const String _userAgent =
    'Mozilla/5.0 (Android) AppleWebKit/537.36 Chrome/120 Safari/537.36';
const String _htmlAccept =
    'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
const String _imageAccept = 'image/png,image/*;q=0.8,*/*;q=0.5';

class PitcCaptchaException implements Exception {
  final String message;

  const PitcCaptchaException(this.message);

  @override
  String toString() => message;
}

class _ParsedFormState {
  final Uri postUri;
  final Map<String, String> hiddenFields;
  final String? captchaFieldName;
  final String? captchaImagePath;
  final int captchaMaxLength;
  final bool hasSearchForm;

  const _ParsedFormState({
    required this.postUri,
    required this.hiddenFields,
    required this.captchaFieldName,
    required this.captchaImagePath,
    required this.captchaMaxLength,
    required this.hasSearchForm,
  });
}

class PitcBillSession {
  final http.Client _client;
  final bool _ownsClient;
  final Uri pageUri;
  Uri _postUri;
  final String referenceNumber;
  final String company;
  final String meterId;
  final Map<String, String> _cookies;
  Map<String, String> _hiddenFields;
  String? _captchaFieldName;
  String? _captchaImagePath;
  int captchaMaxLength;
  Uint8List? _captchaImageBytes;

  PitcBillSession._({
    required http.Client client,
    required bool ownsClient,
    required this.pageUri,
    required Uri postUri,
    required this.referenceNumber,
    required this.company,
    required this.meterId,
    required Map<String, String> cookies,
    required Map<String, String> hiddenFields,
    required String? captchaFieldName,
    required String? captchaImagePath,
    required this.captchaMaxLength,
    required Uint8List? captchaImageBytes,
  })  : _client = client,
        _ownsClient = ownsClient,
        _postUri = postUri,
        _cookies = cookies,
        _hiddenFields = hiddenFields,
        _captchaFieldName = captchaFieldName,
        _captchaImagePath = captchaImagePath,
        _captchaImageBytes = captchaImageBytes;

  bool get requiresCaptcha =>
      _captchaImageBytes != null && _captchaFieldName != null;

  Uint8List? get captchaImageBytes => _captchaImageBytes;

  @visibleForTesting
  Map<String, String> get hiddenFieldsForTest =>
      Map.unmodifiable(_hiddenFields);

  String _cookieHeaderString() {
    return _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  Map<String, String> _buildHeaders({
    required String accept,
    String? referer,
    String? origin,
    String? contentType,
  }) {
    final headers = <String, String>{
      'User-Agent': _userAgent,
      'Accept': accept,
    };
    if (referer != null) headers['Referer'] = referer;
    if (origin != null) headers['Origin'] = origin;
    if (contentType != null) headers['Content-Type'] = contentType;
    final cookieHeader = _cookieHeaderString();
    if (cookieHeader.isNotEmpty) {
      headers['Cookie'] = cookieHeader;
    }
    return headers;
  }

  Future<Uint8List> _fetchCaptchaImage(Uri imageUri) async {
    final response = await _client
        .get(
          imageUri,
          headers: _buildHeaders(
            accept: _imageAccept,
            referer: pageUri.toString(),
          ),
        )
        .timeout(const Duration(seconds: 15));
    _mergeSetCookies(_cookies, response.headers);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
          'Could not load CAPTCHA image (HTTP ${response.statusCode}).');
    }
    if (response.bodyBytes.isEmpty) {
      throw Exception('CAPTCHA image response was empty.');
    }
    _captchaImageBytes = response.bodyBytes;
    return response.bodyBytes;
  }

  Future<Uint8List> refreshCaptcha() async {
    final rawPath = _captchaImagePath;
    String path = '/CaptchaImageHandler.ashx';
    if (rawPath != null && rawPath.isNotEmpty) {
      final parsed = Uri.tryParse(rawPath);
      if (parsed != null && parsed.path.isNotEmpty) {
        path = parsed.path;
      }
    }
    final baseResolved = pageUri.resolve(path);
    final refreshUri = baseResolved.replace(
      queryParameters: {
        't': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
    return _fetchCaptchaImage(refreshUri);
  }

  Future<BillInfo> submit({String? captchaCode}) async {
    final trimmedCaptcha = (captchaCode ?? '').trim();
    if (requiresCaptcha && trimmedCaptcha.isEmpty) {
      throw const PitcCaptchaException('Please enter the CAPTCHA code.');
    }

    final form = Map<String, String>.from(_hiddenFields);
    form['rbSearchByList'] = 'refno';
    form['searchTextBox'] = referenceNumber;
    form['ruCodeTextBox'] = '';
    form['btnSearch'] = 'Search';
    if (_captchaFieldName != null && captchaCode != null) {
      form[_captchaFieldName!] = trimmedCaptcha;
    }

    final request = http.Request('POST', _postUri)
      ..followRedirects = false
      ..headers.addAll(
        _buildHeaders(
          accept: _htmlAccept,
          referer: pageUri.toString(),
          origin: pitcBaseUrl,
          contentType: 'application/x-www-form-urlencoded',
        ),
      )
      ..bodyFields = form;

    var response = await http.Response.fromStream(
      await _client.send(request).timeout(const Duration(seconds: 20)),
    );
    _mergeSetCookies(_cookies, response.headers);

    var currentUri = _postUri;
    var redirectCount = 0;
    while (response.statusCode >= 300 &&
        response.statusCode < 400 &&
        redirectCount < 3) {
      final location = response.headers['location'];
      if (location == null || location.isEmpty) {
        throw Exception('$company did not return a bill location.');
      }
      final nextUri = currentUri.resolve(location);
      response = await _client
          .get(
            nextUri,
            headers: _buildHeaders(
              accept: _htmlAccept,
              referer: currentUri.toString(),
            ),
          )
          .timeout(const Duration(seconds: 20));
      _mergeSetCookies(_cookies, response.headers);
      currentUri = nextUri;
      redirectCount++;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('$company bill lookup returned ${response.statusCode}');
    }

    final parsed = parsePitcBillHtml(response.body);
    if (parsed != null &&
        (parsed.previousReading != null ||
            parsed.currentReading != null ||
            parsed.unitsBilled != null)) {
      final current = parsed.currentReading ?? 1000;
      final previous =
          parsed.previousReading ?? (current - (parsed.unitsBilled ?? 100));
      final readingDate = parsed.readingDate ??
          DateTime.now().toIso8601String().substring(0, 10);
      if (current > 0 || previous > 0) {
        return BillInfo(
          meterId: meterId,
          fetchedAt: DateTime.now().toUtc().toIso8601String(),
          referenceNumber: parsed.referenceNumber ?? referenceNumber,
          consumerId: parsed.consumerId,
          company: company,
          billingMonth: parsed.billingMonth ?? readingDate.substring(0, 7),
          previousReading: previous,
          currentReading: current,
          readingDate: readingDate,
          nextReadingDate: _addMonth(readingDate),
          unitsBilled: parsed.unitsBilled ??
              (current - previous).clamp(0, 999999).toInt(),
          amountPkr: parsed.amountPkr,
          dueDate: parsed.dueDate,
          status: 'available',
        );
      }
    }

    final document = html_parser.parse(response.body);
    final formState = _parseFormState(document, currentUri);
    if (formState.hasSearchForm) {
      final errorMessage = _extractVisibleError(document);
      _hiddenFields = formState.hiddenFields;
      _postUri = formState.postUri;
      _captchaFieldName = formState.captchaFieldName;
      _captchaImagePath = formState.captchaImagePath;
      captchaMaxLength = formState.captchaMaxLength;

      if (formState.captchaImagePath != null &&
          formState.captchaImagePath!.isNotEmpty) {
        await _fetchCaptchaImage(
            currentUri.resolve(formState.captchaImagePath!));
      } else if (_captchaFieldName != null) {
        await refreshCaptcha();
      }

      throw PitcCaptchaException(
        errorMessage ??
            'Incorrect CAPTCHA code or bill unavailable. Please try again.',
      );
    }

    throw Exception(
      'Bill data could not be retrieved from $company portal. Please check the reference number or try again later.',
    );
  }

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}

Future<PitcBillSession> startPitcBillSession(
  String referenceNumber,
  String company, {
  String meterId = 'temp',
  http.Client? client,
}) async {
  final cleanReference = referenceNumber.replaceAll(RegExp(r'\D'), '');
  final cleanCompany = company.trim().toUpperCase();
  final slug =
      pitcProviderSlugs[cleanCompany] ?? '${cleanCompany.toLowerCase()}bill';
  if (!RegExp(r'^\d{10,14}$').hasMatch(cleanReference)) {
    throw Exception(
      'Enter the 10 to 14 digit reference number printed on the bill',
    );
  }

  final pageUri = Uri.parse('$pitcBaseUrl/$slug');
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  final cookies = <String, String>{};

  try {
    final initial = await httpClient.get(
      pageUri,
      headers: const {
        'User-Agent': _userAgent,
        'Accept': _htmlAccept,
      },
    ).timeout(const Duration(seconds: 15));
    if (initial.statusCode < 200 || initial.statusCode >= 300) {
      throw Exception('$company bill page returned ${initial.statusCode}');
    }
    _mergeSetCookies(cookies, initial.headers);

    final document = html_parser.parse(initial.body);
    final formState = _parseFormState(document, pageUri);

    final session = PitcBillSession._(
      client: httpClient,
      ownsClient: ownsClient,
      pageUri: pageUri,
      postUri: formState.postUri,
      referenceNumber: cleanReference,
      company: company,
      meterId: meterId,
      cookies: cookies,
      hiddenFields: formState.hiddenFields,
      captchaFieldName: formState.captchaFieldName,
      captchaImagePath: formState.captchaImagePath,
      captchaMaxLength: formState.captchaMaxLength,
      captchaImageBytes: null,
    );

    if (formState.captchaImagePath != null &&
        formState.captchaImagePath!.isNotEmpty &&
        formState.captchaFieldName != null) {
      await session._fetchCaptchaImage(
        pageUri.resolve(formState.captchaImagePath!),
      );
    }

    return session;
  } catch (_) {
    if (ownsClient) {
      httpClient.close();
    }
    rethrow;
  }
}

Future<BillInfo> fetchPitcBill(
  String referenceNumber,
  String company, {
  String meterId = 'temp',
}) async {
  final session = await startPitcBillSession(
    referenceNumber,
    company,
    meterId: meterId,
  );
  try {
    if (session.requiresCaptcha) {
      throw const PitcCaptchaException(
        'CAPTCHA verification is required to fetch this bill.',
      );
    }
    return await session.submit();
  } finally {
    session.close();
  }
}

_ParsedFormState _parseFormState(html_dom.Document document, Uri baseUri) {
  final form = document.querySelector('form#SubmitForm') ??
      document.querySelector('form');
  final action = form?.attributes['action'];
  final postUri =
      (action != null && action.isNotEmpty) ? baseUri.resolve(action) : baseUri;

  final hiddenFields = <String, String>{};
  for (final input in document.querySelectorAll('input[type="hidden"]')) {
    final name = input.attributes['name'];
    if (name != null && name.isNotEmpty) {
      hiddenFields[name] = input.attributes['value'] ?? '';
    }
  }

  html_dom.Element? captchaImg = document.querySelector('#captchaImage');
  captchaImg ??=
      document.querySelectorAll('img').cast<html_dom.Element?>().firstWhere(
            (el) =>
                (el?.attributes['src'] ?? '').toLowerCase().contains('captcha'),
            orElse: () => null,
          );
  final captchaImagePath = captchaImg?.attributes['src'];

  html_dom.Element? captchaInput = document.querySelector(
    'input#captchaInput, input[name="captchaInput"]',
  );
  captchaInput ??=
      document.querySelectorAll('input').cast<html_dom.Element?>().firstWhere(
    (el) {
      if (el == null) return false;
      final type = (el.attributes['type'] ?? '').toLowerCase();
      if (type == 'hidden' || type == 'submit' || type == 'radio') {
        return false;
      }
      final name = (el.attributes['name'] ?? '').toLowerCase();
      final id = (el.attributes['id'] ?? '').toLowerCase();
      return name.contains('captcha') || id.contains('captcha');
    },
    orElse: () => null,
  );

  final captchaFieldName =
      captchaInput?.attributes['name'] ?? captchaInput?.attributes['id'];
  final rawMaxLength = captchaInput?.attributes['maxlength'];
  final captchaMaxLength = int.tryParse(rawMaxLength ?? '') ?? 4;

  final hasSearchForm = captchaImg != null ||
      captchaInput != null ||
      document.querySelector('#searchTextBox') != null;

  return _ParsedFormState(
    postUri: postUri,
    hiddenFields: hiddenFields,
    captchaFieldName: captchaFieldName,
    captchaImagePath: captchaImagePath,
    captchaMaxLength: captchaMaxLength > 0 ? captchaMaxLength : 4,
    hasSearchForm: hasSearchForm,
  );
}

String? _extractVisibleError(html_dom.Document document) {
  const selectors = ['#ua', '.color-red', '.text-danger', '.alert-danger'];
  for (final selector in selectors) {
    for (final element in document.querySelectorAll(selector)) {
      if (_isHiddenByInlineStyle(element)) continue;
      final cleaned = _normalizeErrorText(element.text);
      if (cleaned != null) return cleaned;
    }
  }

  for (final span in document.querySelectorAll('span')) {
    if (_isHiddenByInlineStyle(span)) continue;
    final id = (span.attributes['id'] ?? '').toLowerCase();
    final style = (span.attributes['style'] ?? '').toLowerCase();
    final looksLikeError = id.contains('validator') ||
        id.contains('error') ||
        id.contains('msg') ||
        style.contains('color:red') ||
        style.contains('color: red');
    if (!looksLikeError) continue;
    final cleaned = _normalizeErrorText(span.text);
    if (cleaned != null) return cleaned;
  }

  return null;
}

bool _isHiddenByInlineStyle(html_dom.Element element) {
  final style = (element.attributes['style'] ?? '').toLowerCase();
  return RegExp(r'display\s*:\s*none|visibility\s*:\s*hidden').hasMatch(style);
}

String? _normalizeErrorText(String raw) {
  final normalized = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length < 3) return null;
  if (RegExp(r'^[\*\-\.\:]+$').hasMatch(normalized)) return null;
  final lower = normalized.toLowerCase();
  if (lower == 'enter the code from the image') return null;
  return normalized;
}

void _mergeSetCookies(
  Map<String, String> target,
  Map<String, String> headers,
) {
  final raw = headers['set-cookie'];
  if (raw == null || raw.isEmpty) return;
  for (final cookie in raw.split(RegExp(r',(?=\s*[^;,]+=)'))) {
    final pair = cookie.split(';').first.trim();
    final eqIndex = pair.indexOf('=');
    if (eqIndex > 0) {
      final name = pair.substring(0, eqIndex).trim();
      final value = pair.substring(eqIndex + 1);
      if (name.isNotEmpty) {
        target[name] = value;
      }
    }
  }
}

String _addMonth(String iso) {
  final date = DateTime.parse(iso);
  final next = DateTime(date.year, date.month + 1, date.day);
  return '${next.year}-${next.month.toString().padLeft(2, '0')}-${next.day.toString().padLeft(2, '0')}';
}
