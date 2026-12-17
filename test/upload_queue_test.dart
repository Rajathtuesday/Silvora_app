import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:silvora_app/services/upload_queue.dart';

UploadItem file(String name, {int size = 1000, String? id}) =>
    UploadItem(path: '/cache/file_picker/$name', size: size, uploadId: id);

void main() {
  group('UploadQueue (17 Dec 2026: several files at once)', () {
    test('several picked files wait in the order picked, each once', () {
      final queue = UploadQueue();
      expect(queue.add([file('a.pdf'), file('b.jpg'), file('c.mp4')]), 3);
      expect(queue.add([file('b.jpg'), file('d.txt')]), 1, reason: 'picking b.jpg again does not upload it twice');
      expect(queue.items.map((i) => i.name), ['a.pdf', 'b.jpg', 'c.mp4', 'd.txt']);
      expect(queue.next!.name, 'a.pdf');
      expect(queue.toSend, 4);
    });

    test('one at a time: the next is the first still waiting', () {
      final queue = UploadQueue()..add([file('a'), file('b'), file('c')]);
      queue.items[0].status = UploadStatus.done;
      queue.items[1].status = UploadStatus.uploading;
      expect(queue.next!.name, 'c');
      expect(queue.positionOf(queue.items[1]), 2, reason: '"File 2 of 3"');
    });

    test('a file can be taken off the list while waiting or after failing, never while uploading or done', () {
      final queue = UploadQueue()..add([file('a'), file('b'), file('c'), file('d')]);
      queue.items[1].status = UploadStatus.uploading;
      queue.items[2].status = UploadStatus.done;
      queue.items[3].status = UploadStatus.failed;
      expect(queue.remove('/cache/file_picker/b'), isFalse);
      expect(queue.remove('/cache/file_picker/c'), isFalse);
      expect(queue.remove('/cache/file_picker/d'), isTrue);
      expect(queue.remove('/cache/file_picker/a'), isTrue);
      expect(queue.items.map((i) => i.name), ['b', 'c']);
    });

    test('Retry puts the failed ones back in line with their upload ids, so they resume', () {
      final queue = UploadQueue()..add([file('a'), file('b')]);
      queue.items[0]
        ..status = UploadStatus.failed
        ..problem = 'Connection dropped'
        ..uploadId = 'u-1';
      queue.items[1].status = UploadStatus.done;
      expect(queue.toSend, 1);
      queue.retryFailed();
      expect(queue.next!.uploadId, 'u-1');
      expect(queue.next!.problem, isNull);
      expect(queue.allDone, isFalse);
      queue.items[0].status = UploadStatus.done;
      expect(queue.allDone, isTrue);
    });

    test('what is kept for later: files not started, never the one in flight or one already sent', () {
      final queue = UploadQueue()..add([file('a', id: 'u-1'), file('b'), file('c'), file('d')]);
      queue.items[0].status = UploadStatus.uploading;
      queue.items[1].status = UploadStatus.done;
      expect(queue.waitingPaths(), ['/cache/file_picker/c', '/cache/file_picker/d'],
          reason: 'the started one is kept as the active upload, with its id');
      expect(queue.waitingPaths(except: queue.items[2]), ['/cache/file_picker/d']);
    });

    test('sizes add up for the pick area', () {
      final queue = UploadQueue()..add([file('a', size: 1500), file('b', size: 2500)]);
      expect(queue.totalBytes, 4000);
    });
  });

  group('PendingUploads: what survives closing the app or a lock', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('nothing kept: empty', () async {
      expect((await PendingUploads.load()).isEmpty, isTrue);
    });

    test('the file in flight and the ones waiting come back together', () async {
      await PendingUploads.setActive('u-7', '/cache/a.pdf');
      await PendingUploads.setWaiting(['/cache/b.jpg', '/cache/c.mp4']);
      final pending = await PendingUploads.load();
      expect(pending.activeId, 'u-7');
      expect(pending.activePath, '/cache/a.pdf');
      expect(pending.waiting, ['/cache/b.jpg', '/cache/c.mp4']);
      expect(pending.isEmpty, isFalse);
    });

    test('an upload left by the one-file version (only the active keys) still resumes', () async {
      SharedPreferences.setMockInitialValues({
        PendingUploads.activeIdKey: 'u-old',
        PendingUploads.activePathKey: '/cache/old.pdf',
      });
      final pending = await PendingUploads.load();
      expect(pending.activeId, 'u-old');
      expect(pending.waiting, isEmpty);
      expect(pending.isEmpty, isFalse);
    });

    test('finishing clears the active one; clearing all leaves nothing', () async {
      await PendingUploads.setActive('u-7', '/cache/a.pdf');
      await PendingUploads.setWaiting(['/cache/b.jpg']);
      await PendingUploads.clearActive();
      var pending = await PendingUploads.load();
      expect(pending.activeId, isNull);
      expect(pending.waiting, ['/cache/b.jpg']);
      await PendingUploads.clearAll();
      pending = await PendingUploads.load();
      expect(pending.isEmpty, isTrue);
    });
  });
}
