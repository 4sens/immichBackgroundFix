import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/config/backup_config.dart';
import 'package:immich_mobile/domain/services/upload_handover.service.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/services/background_upload.service.dart';
import 'package:immich_mobile/services/foreground_upload.service.dart';
import 'package:immich_mobile/utils/upload_speed_calculator.dart';
import 'package:mocktail/mocktail.dart';

class MockForegroundUploadService extends Mock implements ForegroundUploadService {}

class MockBackgroundUploadService extends Mock implements BackgroundUploadService {}

class MockUploadHandoverService extends Mock implements UploadHandoverService {}

void main() {
  late MockForegroundUploadService foregroundUploadService;
  late MockBackgroundUploadService backgroundUploadService;
  late MockUploadHandoverService uploadHandoverService;
  late BackupNotifier notifier;

  setUpAll(() {
    registerFallbackValue(Completer<void>());
    registerFallbackValue(const UploadCallbacks());
  });

  setUp(() {
    foregroundUploadService = MockForegroundUploadService();
    backgroundUploadService = MockBackgroundUploadService();
    uploadHandoverService = MockUploadHandoverService();
    notifier = BackupNotifier(
      foregroundUploadService,
      backgroundUploadService,
      UploadSpeedManager(),
      uploadHandoverService,
    );
    addTearDown(() {
      if (notifier.mounted) {
        notifier.dispose();
      }
    });
  });

  void mockCounts({required int total, required int remainder, int processing = 0}) {
    when(
      () => foregroundUploadService.getBackupCounts('user-1'),
    ).thenAnswer((_) async => (total: total, remainder: remainder, processing: processing));
  }

  // Drives a backup run so we can grab the onSuccess callback the notifier wires up.
  Future<void Function(String, String)> startAndCaptureOnSuccess() async {
    void Function(String, String)? onSuccess;
    when(
      () => foregroundUploadService.uploadCandidates(
        any(),
        any(),
        callbacks: any(named: 'callbacks'),
        canStartNext: any(named: 'canStartNext'),
      ),
    ).thenAnswer((invocation) async {
      onSuccess = (invocation.namedArguments[#callbacks] as UploadCallbacks).onSuccess;
    });
    await notifier.startForegroundBackup('user-1');
    return onSuccess!;
  }

  group('foreground backup counts', () {
    test('successes move one asset from remainder to backup', () async {
      mockCounts(total: 25, remainder: 25);
      final onSuccess = await startAndCaptureOnSuccess();

      for (var i = 0; i < 10; i++) {
        onSuccess('asset-$i', 'remote-$i');
      }

      expect(notifier.state.remainderCount, 15);
      expect(notifier.state.backupCount, 10);
      expect(notifier.state.backupCount + notifier.state.remainderCount, notifier.state.totalCount);
    });

    test('a duplicate success after pause and resume cannot go below zero', () async {
      // #26215: app pauses mid-backup, sync has not recorded the upload yet, so the
      // resumed run re-uploads the same asset and the server answers 200 duplicate.
      // The start of each run re-baselines the counters from the DB, so the duplicate
      // success is counted against a baseline that includes the asset again.
      mockCounts(total: 1, remainder: 1);

      final firstRun = await startAndCaptureOnSuccess();
      expect(notifier.state.remainderCount, 1);
      firstRun('asset-1', 'remote-1');
      expect(notifier.state.remainderCount, 0);

      notifier.stopForegroundBackup(reason: "test");

      final resumedRun = await startAndCaptureOnSuccess();
      expect(notifier.state.remainderCount, 1);
      verify(() => foregroundUploadService.getBackupCounts('user-1')).called(2);

      resumedRun('asset-1', 'remote-1');
      expect(notifier.state.remainderCount, 0);
      expect(notifier.state.backupCount, 1);
    });

    test('a drifted counter state heals at run start', () async {
      mockCounts(total: 91, remainder: 7);
      notifier.state = notifier.state.copyWith(totalCount: 91, backupCount: 103, remainderCount: -12);

      await startAndCaptureOnSuccess();

      expect(notifier.state.totalCount, 91);
      expect(notifier.state.remainderCount, 7);
      expect(notifier.state.backupCount, 84);
    });

    test('on iOS uploads start only after the background queue is cancelled', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      mockCounts(total: 1, remainder: 1);
      final cancel = Completer<int>();
      when(() => backgroundUploadService.cancel()).thenAnswer((_) => cancel.future);
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).thenAnswer((_) async {});

      final backup = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      verifyNever(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      );

      cancel.complete(0);
      await backup;
      verify(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).called(1);
    });

    test('a late success after dispose does not throw', () async {
      mockCounts(total: 2, remainder: 2);
      final onSuccess = await startAndCaptureOnSuccess();
      notifier.dispose();

      onSuccess('asset-1', 'remote-1');
    });
  });

  group('overlapping runs', () {
    test('starting while a run is active keeps the uploads going and runs again afterwards', () async {
      mockCounts(total: 2, remainder: 2);
      final firstRun = Completer<void>();
      final cancelTokens = <Completer<void>>[];
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).thenAnswer((invocation) {
        cancelTokens.add(invocation.positionalArguments[1] as Completer<void>);
        return cancelTokens.length == 1 ? firstRun.future : Future.value();
      });

      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      final secondStart = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();

      expect(cancelTokens, hasLength(1));
      expect(cancelTokens.single.isCompleted, isFalse);

      firstRun.complete();
      await Future.wait([run, secondStart]);

      expect(cancelTokens, hasLength(2));
      expect(cancelTokens.any((token) => token.isCompleted), isFalse);
    });

    test('a stopped run is not run again', () async {
      mockCounts(total: 1, remainder: 1);
      final firstRun = Completer<void>();
      var calls = 0;
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).thenAnswer((_) {
        calls++;
        return firstRun.future;
      });

      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      unawaited(notifier.startForegroundBackup('user-1'));
      notifier.stopForegroundBackup(reason: "test");
      firstRun.complete();
      await run;

      expect(calls, 1);
    });
  });

  group('background handover', () {
    late Completer<void> uploads;
    late Completer<void> cancelToken;
    late UploadCallbacks callbacks;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      mockCounts(total: 1, remainder: 1);
      uploads = Completer<void>();
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).thenAnswer((invocation) {
        cancelToken = invocation.positionalArguments[1] as Completer<void>;
        callbacks = invocation.namedArguments[#callbacks] as UploadCallbacks;
        return uploads.future;
      });
      when(
        () => uploadHandoverService.start(
          title: any(named: 'title'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((_) async => true);
      when(() => uploadHandoverService.stop()).thenAnswer((_) async {});
      when(
        () => uploadHandoverService.update(
          title: any(named: 'title'),
          body: any(named: 'body'),
          progressPercent: any(named: 'progressPercent'),
        ),
      ).thenAnswer((_) async {});
    });

    test('nothing is handed over without a running backup', () async {
      expect(await notifier.continueInBackground(LeaveAppUploadMode.finishAll), isFalse);
      verifyNever(
        () => uploadHandoverService.start(
          title: any(named: 'title'),
          body: any(named: 'body'),
        ),
      );
    });

    test('a running backup keeps uploading in the foreground service until it finishes', () async {
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();

      expect(await notifier.continueInBackground(LeaveAppUploadMode.finishAll), isTrue);
      verify(
        () => uploadHandoverService.start(
          title: any(named: 'title'),
          body: any(named: 'body'),
        ),
      ).called(1);
      verifyNever(() => uploadHandoverService.stop());

      uploads.complete();
      await run;
      await notifier.whenForegroundBackupIdle();

      expect(cancelToken.isCompleted, isFalse);
      verify(() => uploadHandoverService.stop()).called(1);
    });

    test('returning to the app stops the service without interrupting the upload', () async {
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      await notifier.continueInBackground(LeaveAppUploadMode.finishAll);

      notifier.returnToForeground();

      verify(() => uploadHandoverService.stop()).called(1);
      expect(cancelToken.isCompleted, isFalse);

      uploads.complete();
      await run;
      verifyNever(() => uploadHandoverService.stop());
    });

    test('a service that cannot start reports that the backup was not handed over', () async {
      when(
        () => uploadHandoverService.start(
          title: any(named: 'title'),
          body: any(named: 'body'),
        ),
      ).thenAnswer((_) async => false);
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();

      expect(await notifier.continueInBackground(LeaveAppUploadMode.finishAll), isFalse);

      uploads.complete();
      await run;
      verifyNever(() => uploadHandoverService.stop());
    });

    test('upload progress is shown in the service notification', () async {
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      await notifier.continueInBackground(LeaveAppUploadMode.finishAll);

      callbacks.onProgress!('asset-1', 'video.mp4', 50, 100);

      verify(
        () => uploadHandoverService.update(
          title: any(named: 'title'),
          body: 'video.mp4',
          progressPercent: 50,
        ),
      ).called(1);

      uploads.complete();
      await run;
    });

    test('with stop the running backup is not handed over', () async {
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();

      expect(await notifier.continueInBackground(LeaveAppUploadMode.stop), isFalse);
      verifyNever(
        () => uploadHandoverService.start(
          title: any(named: 'title'),
          body: any(named: 'body'),
        ),
      );

      uploads.complete();
      await run;
    });

    test('with finish current the started uploads finish but no new file starts and the run is not repeated', () async {
      var calls = 0;
      bool Function()? canStartNext;
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).thenAnswer((invocation) {
        calls++;
        cancelToken = invocation.positionalArguments[1] as Completer<void>;
        canStartNext = invocation.namedArguments[#canStartNext] as bool Function()?;
        return uploads.future;
      });
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();

      expect(canStartNext!(), isTrue);
      expect(await notifier.continueInBackground(LeaveAppUploadMode.finishCurrent), isTrue);
      expect(canStartNext!(), isFalse);
      unawaited(notifier.startForegroundBackup('user-1'));

      uploads.complete();
      await run;
      await notifier.whenForegroundBackupIdle();

      expect(calls, 1);
      expect(cancelToken.isCompleted, isFalse);
      verify(() => uploadHandoverService.stop()).called(1);
    });

    test('returning to the app lets a finish current backup start new files again', () async {
      bool Function()? canStartNext;
      when(
        () => foregroundUploadService.uploadCandidates(
          any(),
          any(),
          callbacks: any(named: 'callbacks'),
          canStartNext: any(named: 'canStartNext'),
        ),
      ).thenAnswer((invocation) {
        canStartNext = invocation.namedArguments[#canStartNext] as bool Function()?;
        return uploads.future;
      });
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();
      await notifier.continueInBackground(LeaveAppUploadMode.finishCurrent);

      notifier.returnToForeground();

      expect(canStartNext!(), isTrue);
      uploads.complete();
      await run;
    });

    test('on iOS a running backup is not handed over', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      when(() => backgroundUploadService.cancel()).thenAnswer((_) async => 0);
      final run = notifier.startForegroundBackup('user-1');
      await pumpEventQueue();

      expect(await notifier.continueInBackground(LeaveAppUploadMode.finishAll), isFalse);

      uploads.complete();
      await run;
    });
  });
}
