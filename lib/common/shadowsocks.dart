import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, md5, sha1;
import 'package:pointycastle/export.dart';

class ShadowsocksConfig {
  final String host;
  final int port;
  final String password;
  final String method;

  const ShadowsocksConfig({
    required this.host,
    required this.port,
    required this.password,
    required this.method,
  });
}

class ShadowsocksTunnel {
  static Future<SecureSocket> connectSecure({
    required ShadowsocksConfig config,
    required String targetHost,
    required int targetPort,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final localServer = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final incomingFuture = localServer.first;
    Socket? localClient;
    Socket? incoming;
    try {
      localClient = await Socket.connect(
        InternetAddress.loopbackIPv4,
        localServer.port,
        timeout: timeout,
      );
      incoming = await incomingFuture.timeout(timeout);
      await localServer.close();
      _SsSession(
        raw: await Socket.connect(
          config.host,
          config.port,
          timeout: timeout,
        ).timeout(timeout),
        config: config,
        targetHost: targetHost,
        targetPort: targetPort,
      ).attach(incoming);
      return await SecureSocket.secure(
        localClient,
        host: targetHost,
      ).timeout(timeout);
    } catch (_) {
      localClient?.destroy();
      incoming?.destroy();
      await localServer.close();
      rethrow;
    }
  }
}

class _SsSession {
  static const _maxPayload = 0x3FFF;
  static const _saltLength = 32;

  final Socket _raw;
  final String _targetHost;
  final int _targetPort;
  final Uint8List _masterKey;
  final Uint8List _salt;
  late final Uint8List _outKey;

  Socket? _incoming;
  Uint8List? _inKey;
  final List<int> _inBuffer = <int>[];
  var _outNonce = 0;
  var _inNonce = 0;
  var _addrSent = false;
  var _finished = false;

  _SsSession({
    required Socket raw,
    required ShadowsocksConfig config,
    required String targetHost,
    required int targetPort,
  }) : _raw = raw,
       _targetHost = targetHost,
       _targetPort = targetPort,
       _masterKey = _evpBytesToKey(config.password),
       _salt = _randomBytes(_saltLength) {
    _outKey = _hkdfSha1(_masterKey, _salt, 'ss-subkey', 32);
  }

  void attach(Socket incoming) {
    _incoming = incoming;
    incoming.listen(
      _handlePlain,
      onDone: _handlePlainDone,
      onError: (Object _, StackTrace _) => _destroy(),
      cancelOnError: true,
    );
    _raw.listen(
      _handleCipher,
      onDone: _handleCipherDone,
      onError: (Object _, StackTrace _) => _destroy(),
      cancelOnError: true,
    );
  }

  void _handlePlain(List<int> data) {
    if (_finished) return;
    try {
      _sendData(data);
    } catch (_) {
      _destroy();
    }
  }

  void _sendData(List<int> data) {
    final builder = BytesBuilder(copy: false);
    if (!_addrSent) {
      _addrSent = true;
      builder.add(_salt);
      builder.add(_sealChunk(_encodeAddress(_targetHost, _targetPort)));
    }
    for (var offset = 0; offset < data.length; offset += _maxPayload) {
      final end = offset + _maxPayload < data.length
          ? offset + _maxPayload
          : data.length;
      builder.add(_sealChunk(data.sublist(offset, end)));
    }
    if (builder.isNotEmpty) {
      _raw.add(builder.takeBytes());
    }
  }

  Uint8List _sealChunk(List<int> payload) {
    final length = Uint8List(2);
    length.buffer.asByteData().setUint16(0, payload.length, Endian.big);
    final encLength = _seal(_outKey, _outNonce++, length);
    final encPayload = _seal(_outKey, _outNonce++, payload);
    final out = Uint8List(encLength.length + encPayload.length)
      ..setAll(0, encLength)
      ..setAll(encLength.length, encPayload);
    return out;
  }

  void _handleCipher(List<int> data) {
    if (_finished) return;
    _inBuffer.addAll(data);
    try {
      _consumeCipher();
    } catch (_) {
      _destroy();
    }
  }

  void _consumeCipher() {
    var inboundKey = _inKey;
    if (inboundKey == null) {
      if (_inBuffer.length < _saltLength) return;
      final salt = Uint8List.fromList(_inBuffer.sublist(0, _saltLength));
      _inBuffer.removeRange(0, _saltLength);
      inboundKey = _hkdfSha1(_masterKey, salt, 'ss-subkey', 32);
      _inKey = inboundKey;
    }
    while (_inBuffer.length >= 18) {
      final lengthCipher = Uint8List.fromList(_inBuffer.sublist(0, 18));
      final lengthPlain = _open(inboundKey, _inNonce, lengthCipher);
      final length = lengthPlain.buffer.asByteData().getUint16(0, Endian.big);
      final total = 18 + length + 16;
      if (_inBuffer.length < total) return;
      final payloadCipher = Uint8List.fromList(_inBuffer.sublist(18, total));
      _inBuffer.removeRange(0, total);
      _inNonce++;
      final payload = _open(inboundKey, _inNonce++, payloadCipher);
      if (payload.isNotEmpty) {
        _incoming?.add(payload);
      }
    }
  }

  void _handlePlainDone() {
    if (_finished) return;
    _finished = true;
    unawaited(_closeQuietly(_raw));
  }

  void _handleCipherDone() {
    if (_finished) return;
    _finished = true;
    final incoming = _incoming;
    if (incoming != null) {
      unawaited(_flushAndDestroy(incoming));
    }
    unawaited(_closeQuietly(_raw));
  }

  void _destroy() {
    if (_finished) return;
    _finished = true;
    try {
      _incoming?.destroy();
    } catch (_) {
      return;
    }
    try {
      _raw.destroy();
    } catch (_) {
      return;
    }
  }

  Future<void> _closeQuietly(Socket socket) async {
    try {
      await socket.flush();
      await socket.close();
    } catch (_) {
      socket.destroy();
    }
  }

  Future<void> _flushAndDestroy(Socket socket) async {
    try {
      await socket.flush();
    } catch (_) {
      socket.destroy();
      return;
    }
    socket.destroy();
  }
}

Uint8List _randomBytes(int length) {
  final random = Random.secure();
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = random.nextInt(256);
  }
  return bytes;
}

Uint8List _evpBytesToKey(String password) {
  const keyLength = 32;
  final passwordBytes = utf8.encode(password);
  final out = <int>[];
  var previous = const <int>[];
  while (out.length < keyLength) {
    previous = md5.convert(<int>[...previous, ...passwordBytes]).bytes;
    out.addAll(previous);
  }
  return Uint8List.fromList(out.sublist(0, keyLength));
}

Uint8List _hkdfSha1(Uint8List master, Uint8List salt, String info, int length) {
  final prk = Hmac(sha1, salt).convert(master).bytes;
  final infoBytes = utf8.encode(info);
  final out = <int>[];
  var block = const <int>[];
  for (var counter = 1; out.length < length; counter++) {
    block = Hmac(
      sha1,
      prk,
    ).convert(<int>[...block, ...infoBytes, counter]).bytes;
    out.addAll(block);
  }
  return Uint8List.fromList(out.sublist(0, length));
}

Uint8List _nonce(int counter) {
  final nonce = Uint8List(12);
  nonce.buffer.asByteData().setUint32(0, counter, Endian.little);
  return nonce;
}

Uint8List _seal(Uint8List key, int counter, List<int> data) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(KeyParameter(key), 128, _nonce(counter), Uint8List(0)),
    );
  return cipher.process(Uint8List.fromList(data));
}

Uint8List _open(Uint8List key, int counter, Uint8List data) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      false,
      AEADParameters(KeyParameter(key), 128, _nonce(counter), Uint8List(0)),
    );
  return cipher.process(data);
}

Uint8List _encodeAddress(String host, int port) {
  final builder = BytesBuilder(copy: false);
  final address = InternetAddress.tryParse(host);
  if (address != null && address.type == InternetAddressType.IPv4) {
    builder.addByte(1);
    builder.add(address.rawAddress);
  } else if (address != null && address.type == InternetAddressType.IPv6) {
    builder.addByte(4);
    builder.add(address.rawAddress);
  } else {
    final hostBytes = utf8.encode(host);
    builder.addByte(3);
    builder.addByte(hostBytes.length);
    builder.add(hostBytes);
  }
  builder.addByte((port >> 8) & 0xFF);
  builder.addByte(port & 0xFF);
  return builder.toBytes();
}
