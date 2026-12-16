@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_litert/src/model_loading/model_cache_io.dart';
import 'package:flutter_test/flutter_test.dart';

import 'child_process.dart';

/// The resumable `.part` file between two processes: a second process (the
/// Dart SDK's `dart` running model_cache_holder.dart) holds it, then is
/// killed.
void main() {
  final sep = Platform.pathSeparator;
  final sha = 'ab' * 32;
  final partName = 'm.bin.${sha.substring(0, 16)}.part';

  test('a part another process holds is refused, also after an isolate of that '
      'process asked for it; once that process is killed, its bytes are '
      'continued', () async {
    final directory = await Directory.systemTemp.createTemp('model_process_');
    addTearDown(() => directory.delete(recursive: true));
    List<String> folder() =>
        directory.listSync().map((e) => e.path.split(sep).last).toList()
          ..sort();

    final holder = await ChildProcess.start('model_cache_holder.dart', [
      directory.path,
      sha,
    ]);
    if (holder == null) return;
    // A second isolate of the holder asked for the part and was refused.
    // It did not open the lock file: closing it would have dropped the lock
    // of the whole process on Android, iOS, macOS and Linux.
    expect(
      await holder.firstLine('held '),
      'held ${holder.pid} refused',
      reason: holder.errors,
    );

    final cache = ModelCache(
      packageName: 'p',
      releaseTag: 't',
      directory: directory.path,
    );
    final claim = RegExp(
      '^${RegExp.escape(partName)}\\.${holder.pid}\\.[0-9]+\\.lock\$',
    );
    final held = [
      partName,
      if (!Platform.isWindows) matches(claim),
      '$partName.json',
      if (!Platform.isWindows) '$partName.lock',
    ];
    expect(folder(), held);
    // Refused, and neither a clean-up nor a clear touches it.
    expect(
      await cache.openResumablePart('m.bin', sha256: sha, size: 4 << 20),
      isNull,
    );
    expect(
      await cache.removeStaleParts('m.bin', Duration.zero, sha256: 'cd' * 32),
      0,
    );
    await cache.clear(['m.bin']);
    expect(folder(), held);

    holder.kill();
    await holder.exitCode;
    // Its record still names it and its claim is still there.
    expect(folder(), held);
    final part = (await cache.openResumablePart(
      'm.bin',
      sha256: sha,
      size: 4 << 20,
    ))!;
    expect(part.length, 1 << 20);
    expect(part.origin?.validator, '"v1"');
    await part.keep();
    // A moment later (its claim is too new to be told from one of a
    // process that is about to lock the lock file).
    for (final entity in directory.listSync()) {
      if (claim.hasMatch(entity.path.split(sep).last)) {
        (entity as File).setLastModifiedSync(
          DateTime.now().subtract(const Duration(minutes: 1)),
        );
      }
    }
    await cache.clear(['m.bin']);
    expect(folder(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'removing a claim while an isolate holds the part does not drop the '
    'process lock when another isolate tries to open',
    () async {
      final directory = await Directory.systemTemp.createTemp('model_process_');
      addTearDown(() => directory.delete(recursive: true));
      List<String> folder() =>
          directory.listSync().map((e) => e.path.split(sep).last).toList()
            ..sort();

      final holder = await ChildProcess.start('model_cache_holder.dart', [
        directory.path,
        sha,
        'drop-claim',
      ]);
      if (holder == null) return;
      addTearDown(() async {
        holder.kill();
        await holder.exitCode;
      });
      expect(
        await holder.firstLine('held '),
        'held ${holder.pid} refused',
        reason: holder.errors,
      );

      final cache = ModelCache(
        packageName: 'p',
        releaseTag: 't',
        directory: directory.path,
      );
      // Even though the holder's claim was removed and a second isolate in
      // that process attempted to open the part, the second isolate read the
      // unlocked `.json` record without opening `.lock`, so the holder's
      // POSIX fcntl lock is still held and this process must be refused.
      expect(
        await cache.openResumablePart('m.bin', sha256: sha, size: 4 << 20),
        isNull,
      );
      expect(
        await cache.removeStaleParts('m.bin', Duration.zero, sha256: 'cd' * 32),
        0,
      );
      await cache.clear(['m.bin']);
      expect(folder(), [partName, '$partName.json', '$partName.lock']);

      holder.kill();
      await holder.exitCode;
      final part = (await cache.openResumablePart(
        'm.bin',
        sha256: sha,
        size: 4 << 20,
      ))!;
      expect(part.length, 1 << 20);
      await part.discard();
      expect(folder(), isEmpty);
    },
    skip: Platform.isWindows ? 'locks are per handle on Windows' : null,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'a live process claim older than the setup window is kept on Linux and '
    'Android until that process exits',
    () async {
      final directory = await Directory.systemTemp.createTemp('model_process_');
      final otherDir = await Directory.systemTemp.createTemp('model_live_');
      addTearDown(() => directory.delete(recursive: true));
      addTearDown(() => otherDir.delete(recursive: true));

      final live = await ChildProcess.start('model_cache_holder.dart', [
        otherDir.path,
        sha,
      ]);
      if (live == null) return;
      addTearDown(() async {
        live.kill();
        await live.exitCode;
      });
      expect(
        await live.firstLine('held '),
        'held ${live.pid} refused',
        reason: live.errors,
      );
      final liveInstance = ModelCache.startTimeOf(
        File('/proc/${live.pid}/stat').readAsStringSync(),
      )!;
      final liveClaim =
          File('${directory.path}$sep$partName.${live.pid}.$liveInstance.lock')
            ..writeAsStringSync('${live.pid} $liveInstance 1')
            ..setLastModifiedSync(
              DateTime.now().subtract(const Duration(hours: 2)),
            );

      final cache = ModelCache(
        packageName: 'p',
        releaseTag: 't',
        directory: directory.path,
      );
      final first = (await cache.openResumablePart(
        'm.bin',
        sha256: sha,
        size: 4 << 20,
      ))!;
      await first.discard();
      // The live process's old claim must not have been deleted.
      expect(liveClaim.existsSync(), isTrue);

      live.kill();
      await live.exitCode;
      final second = (await cache.openResumablePart(
        'm.bin',
        sha256: sha,
        size: 4 << 20,
      ))!;
      await second.discard();
      expect(liveClaim.existsSync(), isFalse);
    },
    skip: (Platform.isLinux || Platform.isAndroid)
        ? null
        : '/proc/<pid>/stat liveness check is Linux/Android only',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
