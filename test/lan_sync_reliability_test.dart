import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:Kelivo/core/services/backup/lan_sync.dart';

// Controlled outbound file streams. Both sockets, framing, authentication,
// receive files, timers and completion barriers use the production path.
class _Payload extends Fake implements File {
  _Payload(this.size, this.stream);
  final int size;
  final Stream<List<int>> stream;
  @override
  Future<int> length() async => size;
  @override
  Stream<List<int>> openRead([int? start, int? end]) => stream;
}

enum _Case {
  shorter,
  longer,
  stalled,
  active,
  cleanup,
  invalidBackup,
  slowMerge,
  failedMerge,
}

void main() {
  for (final scenario in _Case.values) {
    test('LAN exchange / ${scenario.name}', () async {
      final ips = (await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      )).expand((entry) => entry.addresses).where(isLanAddress);
      if (ips.isEmpty) {
        markTestSkipped('No private IPv4 interface');
        return;
      }
      const idle = Duration(milliseconds: 800);
      final sessions = [LanSync(), LanSync(transferIdleTimeout: idle)];
      final invite = Completer<String>();
      final resume = Completer<void>();
      final merged = <int>{};
      final released = <int>{};
      final errors = <int, Object>{};
      final receipts = <int>{};
      final progress = [<int>[], <int>[]];
      const blockSize = 8192;
      const count = 12;
      void unblock() {
        if (!resume.isCompleted) resume.complete();
      }

      addTearDown(() {
        unblock();
        for (final session in sessions) {
          session.close();
        }
      });
      Stream<List<int>> source(int side) async* {
        for (var i = 0; i < count; i++) {
          if (side == 0) {
            if (scenario == _Case.stalled && i == 1) await resume.future;
            if (scenario == _Case.active) {
              // Entire file fits inside one receiver write. Individual reads
              // must reset the timer even without a new percentage.
              await Future<void>.delayed(const Duration(milliseconds: 120));
            }
            if (scenario == _Case.shorter && i == count - 1) return;
          }
          yield Uint8List(blockSize);
        }
        if (side == 0 && scenario == _Case.longer) yield [1];
      }

      Future<void> exchange(int side) async {
        try {
          await sessions[side].run(
            host: side == 0 ? ips.first : null,
            join: side == 1 ? LanInvite.parse(await invite.future) : null,
            onInvite: invite.complete,
            exportEncrypted: (_) async =>
                _Payload(blockSize * count, source(side)),
            onTransfer: () {},
            onProgress: progress[side].add,
            onConfirmingReceipt: () => receipts.add(side),
            onMerge: () {},
            mergeEncrypted: (file, _, beforeMerge) async {
              expect(await file.length(), blockSize * count);
              if (scenario == _Case.invalidBackup && side == 0) {
                throw const FormatException('staged backup validation failed');
              }
              await beforeMerge();
              if (scenario == _Case.slowMerge && side == 0) {
                await Future<void>.delayed(idle * 2);
              }
              if (scenario == _Case.failedMerge && side == 0) {
                throw StateError('import failed');
              }
              merged.add(side);
              if (scenario == _Case.cleanup && side == 0) {
                await file.parent.delete(recursive: true);
              }
            },
            releaseExport: (_) async {
              released.add(side);
              if (scenario == _Case.cleanup && side == 1) {
                throw const FileSystemException('cleanup failed');
              }
            },
          );
        } catch (error) {
          errors[side] = error;
        } finally {
          if (side == 1) unblock();
        }
      }

      await Future.wait([
        exchange(0),
        exchange(1),
      ]).timeout(const Duration(seconds: 8));
      expect(released, {0, 1});
      switch (scenario) {
        case _Case.shorter:
        case _Case.longer:
        case _Case.stalled:
          expect(merged, isEmpty);
          // With an extra byte the receiver can have the advertised amount
          // and send its receipt. The sender must never acknowledge or merge.
          expect(receipts, isNot(contains(0)));
          expect(errors, hasLength(2));
          expect(progress.expand((p) => p), isNot(contains(100)));
          if (scenario == _Case.stalled) {
            expect(errors[1], isA<TimeoutException>());
          } else {
            expect(errors[0], isA<FormatException>());
          }
        case _Case.invalidBackup:
          expect(errors, hasLength(2));
          expect(errors[0], isA<FormatException>());
          expect(merged, isEmpty);
          expect(receipts, isNot(contains(0)));
        case _Case.failedMerge:
          expect(errors, hasLength(2));
          expect(merged, {1});
          expect(receipts, {0, 1});
        default:
          expect(errors, isEmpty);
          expect(receipts, {0, 1});
          expect(merged, {0, 1});
          for (final values in progress) {
            expect(values.last, 100);
            expect(values, orderedEquals(values.toSet().toList()..sort()));
          }
      }
    });
  }
}
