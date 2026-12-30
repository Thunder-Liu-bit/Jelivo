import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

List<int> _random() {
  final rng = Random.secure();
  return List.generate(32, (_) => rng.nextInt(256));
}

bool isLanAddress(InternetAddress ip) {
  final b = ip.rawAddress;
  return b.length == 4 &&
      (b[0] == 10 ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168));
}

class LanInvite {
  final InternetAddress address;
  final int port;
  final List<int> _key;
  LanInvite._(this.address, this.port, this._key);
  String get code => 'KLAN1:${address.address}:$port:${base64Url.encode(_key)}';
  factory LanInvite.parse(String value) {
    final parts = value.trim().split(':');
    if (parts.length != 4 ||
        parts.first != 'KLAN1' ||
        parts.last.length != 44) {
      throw const FormatException();
    }
    final ip = InternetAddress.tryParse(parts[1]);
    final port = int.tryParse(parts[2]);
    final key = base64Url.decode(parts.last);
    if (ip == null ||
        !isLanAddress(ip) ||
        port == null ||
        port < 1024 ||
        port > 65535 ||
        key.length != 32) {
      throw const FormatException();
    }
    final invite = LanInvite._(ip, port, key);
    if (invite.code != value.trim()) throw const FormatException();
    return invite;
  }
}

/// One connection per invite. Both callbacks must use the password-protected
/// Kelivo backup format; no plaintext archive is sent over the socket.
class LanSync {
  LanSync({this.transferIdleTimeout = const Duration(seconds: 45)});

  final Duration transferIdleTimeout;
  ServerSocket? _listener;
  Socket? _socket;
  bool _closed = false;
  bool _started = false;
  Timer? _deadline;
  bool _timedOut = false;

  void _expire() {
    _timedOut = true;
    close();
  }

  void _arm(Duration limit) {
    _deadline?.cancel();
    _deadline = Timer(limit, _expire);
  }

  // Monitor bytes, not rounded percentages. A large backup may spend more
  // than one timeout interval at the same percentage while still moving.
  void _watchTransfer(Stopwatch idle) {
    _deadline?.cancel();
    void checkIdle() {
      if (_closed) return;
      final left = transferIdleTimeout - idle.elapsed;
      if (left <= Duration.zero) {
        _expire();
      } else {
        _deadline = Timer(left, checkIdle);
      }
    }

    checkIdle();
  }

  void close() {
    _closed = true;
    _deadline?.cancel();
    unawaited(_listener?.close());
    _socket?.destroy();
  }

  void _check() {
    if (_closed) throw const SocketException('Session closed');
  }

  Future<void> run({
    InternetAddress? host,
    LanInvite? join,
    required void Function(String) onInvite,
    required Future<File> Function(String password) exportEncrypted,
    required Future<void> Function(
      File file,
      String password,
      Future<void> Function() beforeMerge,
    )
    mergeEncrypted,
    required Future<void> Function(File file) releaseExport,
    required void Function() onTransfer,
    void Function(int percent)? onProgress,
    void Function()? onConfirmingReceipt,
    required void Function() onMerge,
  }) async {
    if (_started || (host == null) == (join == null)) {
      throw StateError('Invalid session');
    }
    _started = true;
    _check();
    final serving = host != null;
    final key = join?._key ?? _random();
    File? outgoing;
    Directory? temp;
    try {
      _arm(const Duration(minutes: 2));
      if (host != null) {
        if (!isLanAddress(host)) throw const FormatException();
        final listener = _listener = await ServerSocket.bind(
          host,
          0,
          backlog: 1,
        );
        _check();
        onInvite(LanInvite._(host, listener.port, key).code);
        _socket = await listener.first;
        await listener.close();
        _listener = null;
        if (!isLanAddress(_socket!.remoteAddress)) {
          throw const FormatException();
        }
      } else {
        _socket = await Socket.connect(
          join!.address,
          join.port,
          timeout: const Duration(seconds: 10),
        );
      }
      _check();
      final socket = _socket!;
      unawaited(socket.done.then<void>((_) {}, onError: (Object _) => close()));
      final input = _Reader(socket);
      final nonce = _random();
      socket.add(nonce);
      final peer = await input.read(32).timeout(const Duration(seconds: 10));
      final transcript = serving ? [...nonce, ...peer] : [...peer, ...nonce];
      List<int> tag(String label) => Hmac(
        sha256,
        key,
      ).convert([...utf8.encode('KLAN1:$label:'), ...transcript]).bytes;
      Future<void> confirm(String phase) async {
        _check();
        socket.add(tag('$phase:$serving'));
        await socket.flush();
        final expected = tag('$phase:${!serving}');
        final got = await input.read(32);
        var diff = 0;
        for (var i = 0; i < 32; i++) {
          diff |= got[i] ^ expected[i];
        }
        if (diff != 0) throw const FormatException('Authentication failed');
      }

      await confirm('pair').timeout(const Duration(seconds: 10));
      _check();
      _arm(const Duration(minutes: 30));
      outgoing = await exportEncrypted(
        base64Url.encode(tag('archive:$serving')),
      );
      _check();
      temp = await Directory.systemTemp.createTemp('kelivo_lan_');
      final incoming = File('${temp.path}/incoming.kbackup');
      _check();
      onTransfer();
      _check();
      const maxSize = 8 * 1024 * 1024 * 1024;
      final size = await outgoing.length();
      if (size <= 0 || size > maxSize) {
        throw const FormatException('Archive size');
      }
      // The peer may still be preparing its archive.
      _check();
      _arm(const Duration(minutes: 5));
      socket.add((ByteData(8)..setUint64(0, size)).buffer.asUint8List());
      await socket.flush();
      final length = ByteData.sublistView(await input.read(8)).getUint64(0);
      if (length <= 0 || length > maxSize) {
        throw const FormatException('Archive size');
      }
      final idle = Stopwatch()..start();
      _watchTransfer(idle);
      var transferred = 0;
      var lastPercent = -1;
      void advance(int bytes) {
        transferred += bytes;
        if (bytes > 0) idle.reset();
        final percent = min(99, transferred * 100 ~/ (size + length));
        if (percent != lastPercent) {
          lastPercent = percent;
          onProgress?.call(percent);
        }
      }

      advance(0);
      Future<void> send() async {
        var remaining = size;
        var pending = 0;
        await socket.addStream(
          outgoing!.openRead().map((chunk) {
            _check();
            if (chunk.length > remaining) {
              throw const FormatException('Archive size changed');
            }
            remaining -= chunk.length;
            // The sink has accepted the previous chunk. Do not count the
            // current read as sent while the socket is back-pressured.
            advance(pending);
            pending = chunk.length;
            return chunk;
          }),
        );
        _check();
        if (remaining != 0) {
          throw const FormatException('Archive size changed');
        }
        await socket.flush();
        advance(pending);
      }

      Future<void> receive() async {
        final writer = await incoming.open(mode: FileMode.write);
        try {
          for (var left = length; left > 0;) {
            final bytes = await input.read(
              min(left, 256 * 1024),
              onData: idle.reset,
            );
            _check();
            await writer.writeFrom(bytes);
            advance(bytes.length);
            left -= bytes.length;
          }
        } finally {
          await writer.close();
        }
      }

      Future<void> guarded(Future<void> operation) async {
        try {
          await operation;
        } catch (_) {
          close();
          rethrow;
        }
      }

      await Future.wait([guarded(send()), guarded(receive())]);
      _check();
      _deadline?.cancel();
      // Keep the KLAN1 wire format. Only acknowledge receipt once the staged
      // backup has passed local validation, before touching any live data.
      var acknowledged = false;
      var requested = false;
      await mergeEncrypted(
        incoming,
        base64Url.encode(tag('archive:${!serving}')),
        () async {
          if (requested) throw StateError('Duplicate LAN merge');
          requested = true;
          _check();
          // The peer may still be decrypting or validating the backup.
          _arm(const Duration(minutes: 5));
          onConfirmingReceipt?.call();
          await confirm('received');
          _check();
          _deadline?.cancel();
          acknowledged = true;
          onProgress?.call(100);
          onMerge();
        },
      );
      if (!acknowledged) throw StateError('Missing LAN merge confirmation');
      // A completed local import cannot be undone by a lost final reply.
      // Give the other device time to finish its own database operation.
      _arm(const Duration(minutes: 30));
      await confirm('merged');
      _deadline?.cancel();
      try {
        await socket.close();
      } on SocketException {
        // The peer already acknowledged its merge.
      }
    } catch (_) {
      if (_timedOut) throw TimeoutException('LAN sync timed out');
      rethrow;
    } finally {
      close();
      try {
        if (temp != null) await temp.delete(recursive: true);
      } on FileSystemException {
        // A cleanup error must not change a confirmed merge or mask its error.
      }
      try {
        if (outgoing != null) await releaseExport(outgoing);
      } on FileSystemException {
        // The backup staging sweep can retry on the next backup.
      }
    }
  }
}

class _Reader {
  final StreamIterator<Uint8List> chunks;
  Uint8List pending = Uint8List(0);
  _Reader(Socket socket) : chunks = StreamIterator(socket);
  Future<Uint8List> read(int count, {void Function()? onData}) async {
    final result = Uint8List(count);
    var pos = 0;
    while (pos < count) {
      if (pending.isEmpty) {
        if (!await chunks.moveNext()) {
          throw const SocketException('Disconnected');
        }
        pending = chunks.current;
        if (pending.isNotEmpty) onData?.call();
      }
      final n = min(count - pos, pending.length);
      result.setRange(pos, pos + n, pending);
      pending = Uint8List.sublistView(pending, n);
      pos += n;
    }
    return result;
  }
}
