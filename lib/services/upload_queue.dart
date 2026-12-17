// lib/services/upload_queue.dart
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Several files picked at once, uploaded one after another (17 Dec 2026:
/// the picker took one file at a time). Each file is still the resumable,
/// zero-knowledge upload it always was (upload_screen.dart); this only
/// keeps the line of files and what happened to each.
enum UploadStatus { waiting, uploading, done, failed }

class UploadItem {
  UploadItem({required this.path, required this.size, this.uploadId});

  final String path;
  final int size;

  /// The server's id once the upload has started: a retry or a resume
  /// carries on from the chunks already sent.
  String? uploadId;
  UploadStatus status = UploadStatus.waiting;
  double progress = 0;

  /// Why it failed, in words for the person.
  String? problem;

  String get name => path.split(Platform.pathSeparator).last.split('/').last;
}

class UploadQueue {
  final List<UploadItem> items = [];

  bool get isEmpty => items.isEmpty;

  /// Adds files, each once: picking the same file again does not upload it
  /// twice. Returns how many were added.
  int add(Iterable<UploadItem> picked) {
    var added = 0;
    for (final item in picked) {
      if (items.any((i) => i.path == item.path)) continue;
      items.add(item);
      added += 1;
    }
    return added;
  }

  /// Takes a file off the list: one waiting, or one that failed. Never the
  /// one uploading now, nor one already in the vault.
  bool remove(String path) {
    final i = items.indexWhere((x) =>
        x.path == path && (x.status == UploadStatus.waiting || x.status == UploadStatus.failed));
    if (i < 0) return false;
    items.removeAt(i);
    return true;
  }

  /// The next file to upload, oldest pick first.
  UploadItem? get next {
    for (final item in items) {
      if (item.status == UploadStatus.waiting) return item;
    }
    return null;
  }

  /// Failed files go back in line, keeping their upload ids.
  void retryFailed() {
    for (final item in items) {
      if (item.status == UploadStatus.failed) {
        item.status = UploadStatus.waiting;
        item.problem = null;
      }
    }
  }

  int count(UploadStatus status) => items.where((i) => i.status == status).length;

  /// Files still to send: waiting or failed.
  int get toSend => count(UploadStatus.waiting) + count(UploadStatus.failed);

  bool get allDone => items.isNotEmpty && items.every((i) => i.status == UploadStatus.done);

  int get totalBytes => items.fold(0, (sum, i) => sum + i.size);

  /// "File 2 of 5": where the one uploading now stands in the list.
  int positionOf(UploadItem item) => items.indexOf(item) + 1;

  /// Paths still to start, for [PendingUploads.save]: not the one in
  /// flight (that one is the active upload), not the finished ones.
  List<String> waitingPaths({UploadItem? except}) => [
        for (final i in items)
          if (i != except && i.status != UploadStatus.done && i.uploadId == null) i.path,
      ];
}

/// What survives the app being closed or the vault locking mid-upload:
/// the file in flight with its server id (resumed from its last chunk),
/// and the files picked but not started yet.
class PendingUploads {
  static const activeIdKey = "active_upload_id";
  static const activePathKey = "active_upload_path";
  static const waitingKey = "waiting_upload_paths";

  const PendingUploads({this.activeId, this.activePath, this.waiting = const []});

  final String? activeId;
  final String? activePath;
  final List<String> waiting;

  bool get isEmpty => (activeId == null || activePath == null) && waiting.isEmpty;

  static Future<PendingUploads> load() async {
    final prefs = await SharedPreferences.getInstance();
    return PendingUploads(
      activeId: prefs.getString(activeIdKey),
      activePath: prefs.getString(activePathKey),
      waiting: prefs.getStringList(waitingKey) ?? const [],
    );
  }

  static Future<void> setActive(String uploadId, String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(activeIdKey, uploadId);
    await prefs.setString(activePathKey, path);
  }

  static Future<void> clearActive() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(activeIdKey);
    await prefs.remove(activePathKey);
  }

  static Future<void> setWaiting(List<String> paths) async {
    final prefs = await SharedPreferences.getInstance();
    if (paths.isEmpty) {
      await prefs.remove(waitingKey);
    } else {
      await prefs.setStringList(waitingKey, paths);
    }
  }

  static Future<void> clearAll() async {
    await clearActive();
    await setWaiting(const []);
  }
}
