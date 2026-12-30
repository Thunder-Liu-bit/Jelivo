import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';

import '../backup/lan_sync.dart' show isLanAddress;

typedef LanMap = Map<String, dynamic>;

/// Retained only by explicit foreground pairing. The QR secret is exchanged
/// for a new credential inside the pinned TLS session and never stored.
final class LanLink {
  LanLink._(this._target, this._cert, this._key);
  final ChatInvite _target;
  final String? _cert;
  final String? _key;
  bool get serving => _cert != null;
  InternetAddress get address => _target.address;

  LanMap toStorage() => {
    'endpoint': _target.code,
    if (serving) 'cert': _cert,
    if (serving) 'key': _key,
  };

  factory LanLink.fromStorage(LanMap value) {
    final cert = value['cert'] as String?;
    final key = value['key'] as String?;
    if ((cert == null) != (key == null)) throw const FormatException();
    return LanLink._(
      ChatInvite.parse(value['endpoint'] as String, automatic: true),
      cert,
      key,
    );
  }
}

/// A single-use, pinned TLS invitation. The bearer secret authenticates the
/// joining device inside that connection. Never log or persist the invite.
final class ChatInvite {
  ChatInvite._(
    this.address,
    this.port,
    this.pin,
    this._secret, {
    required this.automatic,
  });
  final bool automatic;
  final InternetAddress address;
  final int port;
  final String pin;
  final String _secret;

  String get code =>
      '${automatic ? 'KLAN3' : 'KLAN2'}:${address.address}:$port:$pin:$_secret';

  factory ChatInvite.parse(String value, {bool automatic = false}) {
    final parts = value.trim().split(':');
    if (parts.length != 5 || parts.first != (automatic ? 'KLAN3' : 'KLAN2')) {
      throw const FormatException();
    }
    final ip = InternetAddress.tryParse(parts[1]);
    final port = int.tryParse(parts[2]);
    if (ip == null ||
        !isLanAddress(ip) ||
        port == null ||
        port < 1024 ||
        port > 65535 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(parts[3]) ||
        !RegExp(r'^[A-Za-z0-9_-]{43}=$').hasMatch(parts[4])) {
      throw const FormatException();
    }
    final invite = ChatInvite._(
      ip,
      port,
      parts[3],
      parts[4],
      automatic: automatic,
    );
    if (invite.code != value.trim()) throw const FormatException();
    return invite;
  }
}

String _token() {
  final random = Random.secure();
  return base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
}

typedef _Identity = ({String cert, String key, String pin});
_Identity _issueCertificate({bool automatic = false}) {
  final pair = CryptoUtils.generateEcKeyPair();
  final key = pair.privateKey as ECPrivateKey;
  final csr = X509Utils.generateEccCsrPem(
    {'CN': 'Kelivo LAN'},
    key,
    pair.publicKey as ECPublicKey,
  );
  final cert = X509Utils.generateSelfSignedCertificate(
    key,
    csr,
    automatic ? 3650 : 1,
  );
  return (
    cert: cert,
    key: CryptoUtils.encodeEcPrivateKeyToPem(key),
    pin: sha256.convert(CryptoUtils.getBytesFromPEMString(cert)).toString(),
  );
}

_Identity _issuePairCertificate() => _issueCertificate(automatic: true);

final class LanChannel {
  ServerSocket? _listener;
  ConnectionTask<Socket>? _connecting;
  Socket? _socket;
  late StreamIterator<Uint8List> _chunks;
  Uint8List _pending = Uint8List(0);
  bool _closed = false;
  bool _started = false;
  static const maxFrame = 4 * 1024 * 1024;
  static const _maxBytes = 8 * 1024 * 1024 * 1024;
  int _sent = 0;
  int _received = 0;
  static const _timeout = Duration(seconds: 45);
  static const _connect = Duration(seconds: 15);
  late final bool serving;

  void resetBudget() {
    _sent = 0;
    _received = 0;
  }

  void check() {
    if (_closed) throw const SocketException('Closed');
  }

  void close() {
    _closed = true;
    _connecting?.cancel();
    _socket?.destroy();
    unawaited(_listener?.close());
  }

  Future<T> run<T>({
    InternetAddress? host,
    ChatInvite? join,
    LanLink? reconnect,
    Future<void> Function(LanLink)? onLinked,
    required void Function(String) onInvite,
    required Future<T> Function() exchange,
  }) async {
    final automatic = onLinked != null;
    if (reconnect != null) {
      if (!automatic || host != null || join != null) {
        throw StateError('Invalid link');
      }
      if (reconnect.serving) {
        host = reconnect.address;
      } else {
        join = reconnect._target;
      }
    }
    if (_started ||
        (host == null) == (join == null) ||
        (join != null && join.automatic != automatic)) {
      throw StateError('Invalid session');
    }
    _started = true;
    serving = host != null;
    check();
    try {
      late final String secret;
      late final SecureSocket socket;
      _Identity? identity;
      late ChatInvite endpoint;
      if (host != null) {
        if (!isLanAddress(host)) throw const FormatException();
        final _Identity credentials = reconnect == null
            ? await Isolate.run(
                automatic ? _issuePairCertificate : _issueCertificate,
              )
            : (
                cert: reconnect._cert!,
                key: reconnect._key!,
                pin: reconnect._target.pin,
              );
        identity = credentials;
        check();
        final context = SecurityContext()
          ..useCertificateChainBytes(utf8.encode(credentials.cert))
          ..usePrivateKeyBytes(utf8.encode(credentials.key));
        final listener = _listener = await ServerSocket.bind(
          host,
          reconnect?._target.port ?? 0,
          backlog: 1,
        );
        check();
        secret = reconnect?._target._secret ?? _token();
        endpoint = ChatInvite._(
          host,
          listener.port,
          credentials.pin,
          secret,
          automatic: automatic,
        );
        if (reconnect == null) onInvite(endpoint.code);
        final raw = _socket = await listener.first.timeout(
          const Duration(minutes: 2),
        );
        await listener.close();
        check();
        if (!isLanAddress(raw.remoteAddress)) throw const FormatException();
        socket = await SecureSocket.secureServer(
          raw,
          context,
        ).timeout(_connect);
      } else {
        final target = endpoint = join!;
        secret = target._secret;
        final task = _connecting = await Socket.startConnect(
          target.address,
          target.port,
        );
        if (_closed) task.cancel();
        final raw = _socket = await task.socket.timeout(_connect);
        _connecting = null;
        check();
        socket = await SecureSocket.secure(
          raw,
          host: target.address.address,
          context: SecurityContext(withTrustedRoots: false),
          onBadCertificate: (cert) =>
              sha256.convert(cert.der).toString() == target.pin,
        ).timeout(_connect);
        _socket = socket;
        final cert = socket.peerCertificate;
        if (cert == null || sha256.convert(cert.der).toString() != target.pin) {
          throw const FormatException();
        }
      }
      _socket = socket;
      check();
      socket.setOption(SocketOption.tcpNoDelay, true);
      _chunks = StreamIterator(socket);
      if (serving) {
        final offered = (await read('pair'))['token'];
        if (offered is! String || offered.length != secret.length) {
          throw const FormatException();
        }
        var different = 0;
        for (var i = 0; i < secret.length; i++) {
          different |= offered.codeUnitAt(i) ^ secret.codeUnitAt(i);
        }
        if (different != 0) throw const FormatException();
      } else {
        await send('pair', {'token': secret});
      }
      String? fresh;
      if (serving) {
        if (automatic && reconnect == null) fresh = _token();
        await send('paired', {if (fresh != null) 'credential': fresh});
      } else {
        final response = await read('paired');
        if (automatic && reconnect == null) {
          fresh = response['credential'] as String;
          if (!RegExp(r'^[A-Za-z0-9_-]{43}=$').hasMatch(fresh) ||
              fresh == secret) {
            throw const FormatException();
          }
        }
      }
      if (onLinked != null) {
        final link =
            reconnect ??
            LanLink._(
              ChatInvite._(
                endpoint.address,
                endpoint.port,
                endpoint.pin,
                fresh!,
                automatic: true,
              ),
              identity?.cert,
              identity?.key,
            );
        await onLinked(link);
      }
      return await exchange();
    } finally {
      close();
    }
  }

  Future<Uint8List> _take(int size, Duration timeout) async {
    final result = Uint8List(size);
    var offset = 0;
    while (offset < size) {
      check();
      if (_pending.isEmpty) {
        if (!await _chunks.moveNext().timeout(timeout)) {
          throw const SocketException('Disconnected');
        }
        _pending = _chunks.current;
      }
      final n = min(_pending.length, size - offset);
      result.setRange(offset, offset + n, _pending);
      offset += n;
      _pending = Uint8List.sublistView(_pending, n);
    }
    return result;
  }

  Future<void> bytes(List<int> value) async {
    check();
    _sent += value.length;
    if (value.isEmpty || value.length > maxFrame || _sent > _maxBytes) {
      throw const FormatException();
    }
    final socket = _socket!;
    socket.add((ByteData(4)..setUint32(0, value.length)).buffer.asUint8List());
    socket.add(value);
    await socket.flush().timeout(_timeout);
  }

  Future<Uint8List> receive({
    Duration wait = _timeout,
    int limit = maxFrame,
  }) async {
    final n = ByteData.sublistView(await _take(4, wait)).getUint32(0);
    _received += n;
    if (n == 0 || n > limit || n > maxFrame || _received > _maxBytes) {
      throw const FormatException();
    }
    return _take(n, _timeout);
  }

  Future<void> send(String kind, [LanMap data = const {}]) =>
      bytes(utf8.encode(jsonEncode({'type': kind, ...data})));

  Future<LanMap> read(String kind, {Duration wait = _timeout}) async {
    final data = jsonDecode(utf8.decode(await receive(wait: wait)));
    if (data is! LanMap || data['type'] != kind) throw const FormatException();
    return data;
  }

  /// A bounded, ordered duplex exchange. Neither endpoint waits on a write
  /// while the other has also filled its socket's send buffer.
  Future<LanMap> swap(
    String kind,
    LanMap data, {
    Duration wait = _timeout,
  }) async {
    if (serving) await send(kind, data);
    final other = await read(kind, wait: wait);
    if (!serving) await send(kind, data);
    return other;
  }
}
