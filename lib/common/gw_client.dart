import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/common/shadowsocks.dart';
import 'package:fl_clash/models/profile.dart';
import 'package:shared_preferences/shared_preferences.dart';

class GwLoginResult {
  final bool success;
  final String message;

  const GwLoginResult({required this.success, required this.message});
}

class GwAccountData {
  final SubscriptionInfo info;
  final String subscriptionUrl;
  final String? email;
  final int planId;
  final String planName;

  const GwAccountData({
    required this.info,
    required this.subscriptionUrl,
    required this.email,
    required this.planId,
    required this.planName,
  });

  static GwAccountData? tryParse(Object? raw) {
    Object? data = raw;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } on FormatException {
        return null;
      }
    }
    if (data is! Map) {
      return null;
    }
    final ret = data['ret'];
    if (ret != null && ret != 1) {
      return null;
    }
    final info = data['info'];
    if (info is! Map) {
      return null;
    }
    final user = info['user'];
    if (user is! Map) {
      return null;
    }
    final expireRaw = user['class_expire'];
    var expire = 0;
    if (expireRaw is String) {
      final parsed = DateTime.tryParse(expireRaw.trim().replaceFirst(' ', 'T'));
      if (parsed != null) {
        expire = parsed.millisecondsSinceEpoch ~/ 1000;
      }
    }
    final planId = (user['class'] as num?)?.toInt() ?? 0;
    final subUrl = info['subUrl'] as String? ?? '';
    final token = info['ssrSubToken'] as String? ?? '';
    return GwAccountData(
      info: SubscriptionInfo(
        upload: (user['u'] as num?)?.toInt() ?? 0,
        download: (user['d'] as num?)?.toInt() ?? 0,
        total: (user['transfer_enable'] as num?)?.toInt() ?? 0,
        expire: expire,
      ),
      subscriptionUrl: subUrl.isEmpty ? '' : '$subUrl$token?clash=1',
      email: user['email'] as String?,
      planId: planId,
      planName: planId > 0 ? 'VIP$planId' : '',
    );
  }
}

class GwSubscription {
  final String yaml;
  final GwAccountData account;

  const GwSubscription({required this.yaml, required this.account});
}

class GwService {
  static const _userAgent = 'vtx-gw162-gZUaYs6Kur';
  static const _emailKey = 'gw_email';
  static const _cookiesKey = 'gw_cookies';
  static const _profileIdKey = 'gw_profile_id';

  static const _cloudConfigUrls = [
    'https://gw-opbfrd7p.frank-extend-jacques-oss.best/1.6.2/gw162.json',
    'https://gw-hah6cz04.sneakers-probie-shanghai-oss.best/1.6.2/gw162.json',
    'https://106.75.229.179:60008/16gtwga/gw162.json',
    'https://106.12.81.177:60008/R2Wifyt9/gw162.json',
    'https://2025xixi.su.bcebos.com/gw162.json',
    'https://cunchu12yunti.blob.core.windows.net/app/gw162.json',
  ];

  static const _txtDomains = ['vtxgw.helloshudong.com', 'vtxgw.gwlink.best'];

  static const _dohEndpoints = [
    'https://223.5.5.5/dns-query',
    'https://1.1.1.1/dns-query',
    'https://dns.alidns.com/dns-query',
  ];

  static const _proxyConfig = ShadowsocksConfig(
    host: 'vtx.2025.7.17.gwshudong.lol',
    port: 59999,
    password: 'XqnhglMP154',
    method: 'aes-256-gcm',
  );

  static const _fallbackHosts = [
    'https://nihao.gwshudong.com',
    'https://gwvtxapp01.gwlink.best',
    'https://64.186.226.22',
  ];

  static final GwService instance = GwService._();

  Future<void> _tail = Future<void>.value();
  String? _host;
  bool _useProxy = false;

  GwService._();

  Future<String?> savedEmail() async {
    final prefs = await SharedPreferences.getInstance();
    final email = prefs.getString(_emailKey)?.trim();
    return email == null || email.isEmpty ? null : email;
  }

  Future<void> saveEmail(String email) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_emailKey, email);
  }

  Future<void> clearEmail() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_emailKey);
  }

  Future<int?> profileId() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_profileIdKey);
    return raw == null ? null : int.tryParse(raw);
  }

  Future<void> setProfileId(int id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_profileIdKey, '$id');
  }

  Future<GwLoginResult> login(String email, String password) {
    return _exclusive(() async {
      final l10n = currentAppLocalizations;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final host = await _resolveHost(refresh: attempt > 0);
          return await _loginOnce(host, email, password);
        } on _NetworkFailure {
          _host = null;
          _useProxy = false;
        }
      }
      throw MessageException(l10n.gwServerUnavailable);
    });
  }

  Future<GwLoginResult> _loginOnce(
    String host,
    String email,
    String password,
  ) async {
    final l10n = currentAppLocalizations;
    final body = [
      'email=${Uri.encodeQueryComponent(email)}',
      'passwd=${Uri.encodeQueryComponent(password)}',
      'remember_me=on',
    ].join('&');
    final response = await _request(
      'POST',
      Uri.parse('$host/auth/login'),
      headers: {
        'user-agent': _userAgent,
        'content-type': 'application/x-www-form-urlencoded',
      },
      body: body,
    );
    if (response.statusCode != HttpStatus.ok) {
      throw MessageException(l10n.gwServerUnavailable);
    }
    final decoded = _tryJsonDecode(response.text);
    if (decoded is! Map) {
      return GwLoginResult(success: false, message: l10n.gwLoginFailed);
    }
    final ret = _intOf(decoded['ret'], fallback: 0);
    final message = (decoded['msg'] as String?)?.trim() ?? '';
    if (ret != 1) {
      return GwLoginResult(
        success: false,
        message: message.isNotEmpty ? message : l10n.gwLoginFailed,
      );
    }
    await _saveCookies(_cookiesFrom(response));
    return const GwLoginResult(success: true, message: '');
  }

  Future<GwSubscription> fetchSubscription() {
    return _exclusive(() async {
      final l10n = currentAppLocalizations;
      final cookies = await _loadCookies();
      if (cookies.isEmpty) {
        throw MessageException(l10n.gwNotLoggedIn);
      }
      final cookieHeader = _cookieHeaderOf(cookies);
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final host = await _resolveHost(refresh: attempt > 0);
          return await _fetchSubscriptionOnce(host, cookieHeader);
        } on _NetworkFailure {
          _host = null;
          _useProxy = false;
        }
      }
      throw MessageException(l10n.gwServerUnavailable);
    });
  }

  Future<GwSubscription> _fetchSubscriptionOnce(
    String host,
    String cookieHeader,
  ) async {
    final l10n = currentAppLocalizations;
    final userResponse = await _request(
      'GET',
      Uri.parse('$host/getuserinfo'),
      headers: {'user-agent': _userAgent, 'cookie': cookieHeader},
    );
    if (userResponse.statusCode != HttpStatus.ok) {
      throw MessageException(l10n.gwServerUnavailable);
    }
    final account = GwAccountData.tryParse(_tryJsonDecode(userResponse.text));
    if (account == null) {
      throw MessageException(l10n.gwNotLoggedIn);
    }
    final subscriptionUrl = account.subscriptionUrl;
    if (subscriptionUrl.isEmpty) {
      throw MessageException(l10n.gwSubscriptionFailed);
    }
    final configResponse = await _request(
      'GET',
      Uri.parse(subscriptionUrl),
      headers: {'user-agent': _userAgent, 'cookie': cookieHeader},
      timeout: const Duration(seconds: 30),
    );
    final yaml = configResponse.text;
    if (configResponse.statusCode != HttpStatus.ok ||
        yaml.trim().isEmpty ||
        yaml.trimLeft().startsWith('<') ||
        !yaml.contains('proxies:')) {
      throw MessageException(l10n.gwSubscriptionFailed);
    }
    final headerInfo = SubscriptionInfo.formHString(
      configResponse.header('subscription-userinfo'),
    );
    final info = headerInfo.total > 0 ? headerInfo : account.info;
    return GwSubscription(
      yaml: yaml,
      account: GwAccountData(
        info: info,
        subscriptionUrl: subscriptionUrl,
        email: account.email,
        planId: account.planId,
        planName: account.planName,
      ),
    );
  }

  Future<void> logout() {
    return _exclusive(() async {
      await _clearCookies();
      await clearEmail();
    });
  }

  Future<T> _exclusive<T>(Future<T> Function() action) async {
    final previous = _tail;
    final gate = Completer<void>();
    _tail = gate.future;
    try {
      await previous;
      return await action();
    } finally {
      gate.complete();
    }
  }

  Future<String> _resolveHost({bool refresh = false}) async {
    if (refresh) {
      _host = null;
      _useProxy = false;
    }
    final cached = _host;
    if (cached != null) {
      return cached;
    }
    final launched = <String>{};
    final winner = Completer<({String host, bool useProxy})?>();
    var pendingProbes = 0;
    var pendingSources = 2;
    var sourcesDone = false;

    void completeIfIdle() {
      if (!winner.isCompleted && sourcesDone && pendingProbes == 0) {
        winner.complete(null);
      }
    }

    void addCandidates(Iterable<String> values) {
      if (winner.isCompleted) return;
      for (final raw in values) {
        final candidate = _normalizeHost(raw);
        if (candidate == null || !launched.add(candidate)) continue;
        for (final useProxy in const [false, true]) {
          pendingProbes++;
          unawaited(
            _probeHost(candidate, useProxy: useProxy).then((ok) {
              pendingProbes--;
              if (winner.isCompleted) return;
              if (ok) {
                winner.complete((host: candidate, useProxy: useProxy));
              } else {
                completeIfIdle();
              }
            }),
          );
        }
      }
    }

    Future<void> discover(Future<List<String>> Function() source) async {
      try {
        addCandidates(await source());
      } finally {
        pendingSources--;
        sourcesDone = pendingSources == 0;
        completeIfIdle();
      }
    }

    addCandidates(_fallbackHosts);
    unawaited(discover(_discoverFromTxt));
    unawaited(discover(_discoverFromCloud));
    final result = await winner.future;
    if (result != null) {
      _host = result.host;
      _useProxy = result.useProxy;
      return result.host;
    }
    throw MessageException(currentAppLocalizations.gwServerUnavailable);
  }

  Future<List<String>> _discoverFromTxt() async {
    final hosts = <String>[];
    await Future.wait([
      for (final domain in _txtDomains)
        _queryTxtHosts(domain).then(hosts.addAll),
    ]);
    return hosts;
  }

  Future<List<String>> _queryTxtHosts(String domain) async {
    final query = _buildDnsQuery(domain);
    for (final endpoint in _dohEndpoints) {
      try {
        final response = await _request(
          'POST',
          Uri.parse(endpoint),
          headers: {
            'content-type': 'application/dns-message',
            'accept': 'application/dns-message',
          },
          bodyBytes: query,
          timeout: const Duration(seconds: 5),
        );
        if (response.statusCode != HttpStatus.ok) continue;
        final txts = _parseDnsTxt(response.bytes);
        if (txts.isEmpty) continue;
        final hosts = <String>[];
        for (final txt in txts) {
          hosts.addAll(_extractHttpUrls(txt));
        }
        if (hosts.isNotEmpty) return hosts;
      } on _NetworkFailure {
        continue;
      }
    }
    return const [];
  }

  Future<List<String>> _discoverFromCloud() async {
    final hosts = <String>[];
    await Future.wait(
      _cloudConfigUrls.map((url) async {
        try {
          final response = await _request(
            'GET',
            Uri.parse(url),
            headers: {'user-agent': _userAgent},
            timeout: const Duration(seconds: 4),
          );
          if (response.statusCode != HttpStatus.ok) return;
          final decoded = _tryJsonDecode(response.text);
          if (decoded is! Map) return;
          final homepage = decoded['HomePage'];
          if (homepage is String) hosts.add(homepage);
          final remoteHosts = decoded['RemoteHosts'];
          if (remoteHosts is List) {
            for (final host in remoteHosts) {
              if (host is String) hosts.add(host);
            }
          }
        } on _NetworkFailure {
          return;
        }
      }),
    );
    return hosts;
  }

  Future<bool> _probeHost(String host, {required bool useProxy}) async {
    try {
      final response = await _request(
        'GET',
        Uri.parse('$host/guest_config.txt'),
        headers: {'user-agent': _userAgent},
        timeout: Duration(seconds: useProxy ? 6 : 4),
        useProxy: useProxy,
      );
      if (response.statusCode != HttpStatus.ok) return false;
      return _tryJsonDecode(response.text) is Map;
    } on _NetworkFailure {
      return false;
    }
  }

  Future<_GwResponse> _request(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    String? body,
    List<int>? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
    bool? useProxy,
  }) async {
    final proxy = useProxy ?? _useProxy;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..findProxy = ((_) => 'DIRECT');
    if (proxy) {
      client.connectionFactory = (uri, proxyHost, proxyPort) {
        return ShadowsocksTunnel.connectSecure(
          config: _proxyConfig,
          targetHost: uri.host,
          targetPort: uri.port,
          timeout: const Duration(seconds: 6),
        ).then(
          (socket) =>
              ConnectionTask.fromSocket(Future<Socket>.value(socket), () {}),
        );
      };
    }
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      headers?.forEach(request.headers.set);
      if (bodyBytes != null) {
        request.contentLength = bodyBytes.length;
        request.add(bodyBytes);
      } else if (body != null) {
        request.write(body);
      }
      final response = await request.close().timeout(timeout);
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add).timeout(timeout);
      final resultHeaders = <String, List<String>>{};
      response.headers.forEach((name, values) {
        resultHeaders[name] = values;
      });
      return _GwResponse(
        statusCode: response.statusCode,
        headers: resultHeaders,
        bytes: builder.takeBytes(),
      );
    } on SocketException {
      throw const _NetworkFailure();
    } on HandshakeException {
      throw const _NetworkFailure();
    } on HttpException {
      throw const _NetworkFailure();
    } on TimeoutException {
      throw const _NetworkFailure();
    } finally {
      client.close(force: true);
    }
  }

  Map<String, String> _cookiesFrom(_GwResponse response) {
    final cookies = <String, String>{};
    final values = response.headers['set-cookie'] ?? const <String>[];
    for (final raw in values) {
      final pair = raw.split(';').first.trim();
      final separator = pair.indexOf('=');
      if (separator <= 0) continue;
      final name = pair.substring(0, separator).trim();
      final value = pair.substring(separator + 1).trim();
      if (name.isEmpty || value.isEmpty) continue;
      cookies[name] = value;
    }
    return cookies;
  }

  String _cookieHeaderOf(Map<String, String> cookies) =>
      cookies.entries.map((entry) => '${entry.key}=${entry.value}').join('; ');

  Future<Map<String, String>> _loadCookies() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_cookiesKey);
    if (raw == null || raw.isEmpty) {
      return <String, String>{};
    }
    final decoded = _tryJsonDecode(raw);
    if (decoded is! Map) {
      return <String, String>{};
    }
    return {
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  }

  Future<void> _saveCookies(Map<String, String> cookies) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cookiesKey, jsonEncode(cookies));
  }

  Future<void> _clearCookies() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cookiesKey);
  }
}

class _GwResponse {
  final int statusCode;
  final Map<String, List<String>> headers;
  final Uint8List bytes;

  const _GwResponse({
    required this.statusCode,
    required this.headers,
    required this.bytes,
  });

  String get text => utf8.decode(bytes, allowMalformed: true);

  String? header(String name) {
    final values = headers[name];
    return values == null || values.isEmpty ? null : values.first;
  }
}

class _NetworkFailure implements Exception {
  const _NetworkFailure();
}

Object? _tryJsonDecode(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  try {
    return jsonDecode(trimmed);
  } on FormatException {
    return null;
  }
}

int _intOf(Object? value, {int fallback = -1}) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('$value') ?? fallback;
}

String? _normalizeHost(String raw) {
  var value = raw.trim();
  if (!value.startsWith('https://') && !value.startsWith('http://')) {
    return null;
  }
  while (value.endsWith('/')) {
    value = value.substring(0, value.length - 1);
  }
  return value.isEmpty ? null : value;
}

List<int> _buildDnsQuery(String domain) {
  final builder = BytesBuilder(copy: false)
    ..add([
      0x12,
      0x34,
      0x01,
      0x00,
      0x00,
      0x01,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
      0x00,
    ]);
  for (final label in domain.split('.')) {
    final bytes = ascii.encode(label);
    builder.addByte(bytes.length);
    builder.add(bytes);
  }
  builder.add([0x00, 0x00, 0x10, 0x00, 0x01]);
  return builder.toBytes();
}

int _skipDnsName(List<int> bytes, int offset) {
  var cursor = offset;
  var jumps = 0;
  while (cursor < bytes.length && jumps < 128) {
    jumps++;
    final length = bytes[cursor];
    if (length == 0) return cursor + 1;
    if (length & 0xC0 == 0xC0) return cursor + 2;
    cursor += 1 + length;
  }
  return bytes.length;
}

List<String> _parseDnsTxt(List<int> bytes) {
  if (bytes.length < 12) return const [];
  final flags = (bytes[2] << 8) | bytes[3];
  if (flags & 0x000F != 0) return const [];
  final questions = (bytes[4] << 8) | bytes[5];
  final answers = (bytes[6] << 8) | bytes[7];
  var offset = 12;
  for (var i = 0; i < questions; i++) {
    offset = _skipDnsName(bytes, offset) + 4;
    if (offset > bytes.length) return const [];
  }
  final result = <String>[];
  for (var i = 0; i < answers; i++) {
    offset = _skipDnsName(bytes, offset);
    if (offset + 10 > bytes.length) break;
    final type = (bytes[offset] << 8) | bytes[offset + 1];
    final rdLength = (bytes[offset + 8] << 8) | bytes[offset + 9];
    offset += 10;
    if (offset + rdLength > bytes.length) break;
    if (type == 16) {
      final data = <int>[];
      var cursor = offset;
      final end = offset + rdLength;
      while (cursor < end) {
        final length = bytes[cursor++];
        if (cursor + length > end) break;
        data.addAll(bytes.getRange(cursor, cursor + length));
        cursor += length;
      }
      result.add(utf8.decode(data, allowMalformed: true));
    }
    offset += rdLength;
  }
  return result;
}

Iterable<String> _extractHttpUrls(String text) sync* {
  final pattern = RegExp(r'''https?://[^\s'",\]\}]+''');
  for (final match in pattern.allMatches(text)) {
    yield match.group(0)!;
  }
}
