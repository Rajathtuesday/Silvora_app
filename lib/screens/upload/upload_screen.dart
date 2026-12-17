import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../services/upload_service.dart';
import '../../services/upload_queue.dart';
import '../../services/integrity_service.dart';
import '../files/file_list_screen.dart';
import '../../state/secure_state.dart';
import '../../crypto/hkdf.dart';
import '../../theme/silvora_theme.dart';
import '../../utils/session_lock.dart';

/// What one file's upload came to.
enum _Outcome { done, stopped, problem }

class _Result {
  const _Result(this.outcome, [this.message]);
  final _Outcome outcome;
  final String? message;

  static const done = _Result(_Outcome.done);
  static const stopped = _Result(_Outcome.stopped);
}

class UploadScreen extends StatefulWidget {
  const UploadScreen({super.key});

  @override
  State<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends State<UploadScreen> {
  // Several files, one after another (services/upload_queue.dart).
  final UploadQueue _queue = UploadQueue();
  UploadItem? _current;
  bool _isUploading = false;

  static const int chunkSize = 2 * 1024 * 1024; // 2MB chunks
  final Xchacha20 _algorithm = Xchacha20.poly1305Aead();

  /// The screen is still open and the vault still unlocked. The vault locks
  /// when the screen turns off (main.dart); an upload then stops where it
  /// is and resumes from its last chunk after the next unlock.
  bool get _stillHere => mounted && SecureState.isUnlocked;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkForPendingUpload());
  }

  Future<void> _checkForPendingUpload() async {
    final pending = await PendingUploads.load();
    if (pending.isEmpty || !mounted) return;

    final items = <UploadItem>[];
    var missing = 0;
    if (pending.activeId != null && pending.activePath != null) {
      final file = File(pending.activePath!);
      if (file.existsSync()) {
        items.add(UploadItem(path: file.path, size: file.lengthSync(), uploadId: pending.activeId));
      } else {
        missing += 1;
      }
    }
    for (final path in pending.waiting) {
      if (items.any((i) => i.path == path)) continue;
      final file = File(path);
      if (file.existsSync()) {
        items.add(UploadItem(path: path, size: file.lengthSync()));
      } else {
        missing += 1;
      }
    }
    if (missing > 0) {
      _showSnack(
        missing == 1
            ? "Pending file no longer exists locally. Discarding."
            : "$missing pending files no longer exist locally. Discarding.",
        isError: true,
      );
    }
    if (items.isEmpty) {
      await PendingUploads.clearAll();
      return;
    }
    if (!mounted) return;

    final names = items.take(3).map((i) => i.name).join("\n");
    final more = items.length > 3 ? "\nand ${items.length - 3} more" : "";
    final resume = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SilvoraColors.card2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text("Pending Upload", style: TextStyle(color: SilvoraColors.textPrimary, fontWeight: FontWeight.bold)),
        content: Text(
          "${items.length == 1 ? "An interrupted upload was detected" : "Interrupted uploads were detected"}:\n"
          "$names$more\n\nWould you like to resume securely?",
          style: const TextStyle(color: SilvoraColors.textSecondary, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Discard", style: TextStyle(color: SilvoraColors.error)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text("Resume", style: TextStyle(color: SilvoraColors.primaryLight, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (resume == true && mounted) {
      setState(() => _queue.add(items));
      await _uploadAll();
    } else if (resume == false) {
      await PendingUploads.clearAll();
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? SilvoraColors.error : SilvoraColors.primary,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _pickFiles() async {
    // Choosing several files can take minutes: the picker gets the longer
    // allowance (session_lock.dart); the screen going off still locks.
    final result = await SessionLock.whilePicking(
      () => FilePicker.platform.pickFiles(allowMultiple: true),
    );
    if (result == null || !mounted) return;

    final picked = <UploadItem>[];
    var unreadable = 0;
    for (final file in result.files) {
      final path = file.path;
      if (path == null) {
        unreadable += 1;
        continue;
      }
      picked.add(UploadItem(path: path, size: file.size));
    }
    setState(() => _queue.add(picked));
    if (unreadable > 0) {
      _showSnack(
        unreadable == 1 ? "1 file could not be read and was left out." : "$unreadable files could not be read and were left out.",
        isError: true,
      );
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return "0 B";
    const suffixes = ["B", "KB", "MB", "GB", "TB"];
    var i = 0;
    double d = bytes.toDouble();
    while (d > 1024 && i < suffixes.length - 1) {
      d /= 1024;
      i++;
    }
    return "${d.toStringAsFixed(2)} ${suffixes[i]}";
  }

  void _setProgress(UploadItem item, double value) {
    if (!mounted) return;
    setState(() => item.progress = value);
  }

  /// Uploads every file still to send, one at a time. Stops at the first
  /// problem (no network, quota full), says what it was, and keeps the rest
  /// in line for Retry or for the next time the screen opens.
  Future<void> _uploadAll() async {
    if (_isUploading || _queue.toSend == 0) return;
    setState(() {
      _queue.retryFailed();
      _isUploading = true;
    });

    String? problem;
    var stopped = false;
    while (true) {
      final item = _queue.next;
      if (item == null) break;
      if (!_stillHere) {
        stopped = true;
        break;
      }
      setState(() {
        item.status = UploadStatus.uploading;
        item.progress = 0.01;
        _current = item;
      });
      // Until it has a server id, the file in flight is kept with the waiting ones.
      await PendingUploads.setWaiting(_queue.waitingPaths());

      final result = await _uploadOne(item);
      if (result.outcome == _Outcome.done) {
        if (mounted) {
          setState(() {
            item.status = UploadStatus.done;
            item.progress = 1;
          });
        } else {
          item.status = UploadStatus.done;
        }
        continue;
      }
      if (result.outcome == _Outcome.stopped) {
        item.status = UploadStatus.waiting;
        stopped = true;
        break;
      }
      item.status = UploadStatus.failed;
      item.problem = result.message;
      problem = result.message;
      break;
    }

    // Whatever happened, what is left is kept for next time.
    await PendingUploads.setWaiting(_queue.waitingPaths());
    if (!mounted) return;
    setState(() {
      _isUploading = false;
      _current = null;
    });
    if (stopped) return;
    if (problem != null) {
      _showSnack(problem, isError: true);
      return;
    }
    if (_queue.allDone) {
      await PendingUploads.clearAll();
      if (!mounted) return;
      final n = _queue.items.length;
      _showSnack(n == 1 ? "Vault encrypted and synchronized!" : "$n files encrypted and synchronized!");
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const FileListScreen()));
    }
  }

  /// One file: encrypted chunk by chunk on the phone, sent, sealed with its
  /// integrity manifest and committed. Resumes from the chunks the server
  /// already has when the file has an upload id.
  Future<_Result> _uploadOne(UploadItem item) async {
    final file = File(item.path);
    if (!file.existsSync()) return const _Result(_Outcome.problem, "This file is no longer on the phone.");
    final fileLen = await file.length();
    final existingUploadId = item.uploadId;

    String? uploadId = existingUploadId;
    if (uploadId == null) {
      uploadId = await UploadService.startUpload(
        filename:     item.name,
        fileSize:     fileLen,
        chunkSize:    chunkSize,
        securityMode: "zero_knowledge",
      );
      if (uploadId == null) {
        return const _Result(_Outcome.problem, "Upload creation failed. Quota limit reached?");
      }
      item.uploadId = uploadId;
    }
    await PendingUploads.setActive(uploadId, item.path);
    await PendingUploads.setWaiting(_queue.waitingPaths(except: item));

    final resumeInfo = await UploadService.resumeUpload(uploadId);

    // resumeUpload() already retries transient failures internally. If it
    // STILL couldn't reach the server and this is an actual resume (not a
    // brand new upload we just created a few lines up, where "nothing
    // uploaded yet" is genuinely true), we must not guess. Falling through
    // to `resumeInfo?.uploaded ?? <int>{}` below would treat "couldn't
    // check" the same as "zero chunks uploaded," silently re-uploading an
    // entire large file from scratch on the same flaky connection that
    // caused the original interruption.
    if (resumeInfo == null && existingUploadId != null) {
      return const _Result(_Outcome.problem, "Couldn't check upload status. Will retry on resume.");
    }

    // App was killed after commit but before we cleared the pending marker:
    // the file is already safe on the server, so just finish cleanly.
    if (resumeInfo != null && resumeInfo.committed) {
      await PendingUploads.clearActive();
      return _Result.done;
    }
    if (!_stillHere) return _Result.stopped;

    final uploadedChunks = resumeInfo?.uploaded ?? <int>{};
    final totalChunks    = (fileLen / chunkSize).ceil();

    // Derive secure HKDF per-file key
    final fileKeyBytes = await hkdfSha256(
      ikm:  SecureState.masterKey,
      info: utf8.encode("silvora_file_$uploadId"),
    );
    final secretKey = SecretKey(fileKeyBytes);

    final raf = await file.open();
    try {
      for (int i = 0; i < totalChunks; i++) {
        if (!_stillHere) return _Result.stopped;
        if (uploadedChunks.contains(i)) {
          _setProgress(item, (i + 1) / totalChunks);
          continue;
        }

        await raf.setPosition(i * chunkSize);
        final plain = await raf.read(
          ((i + 1) * chunkSize > fileLen) ? fileLen - i * chunkSize : chunkSize,
        );

        final nonce = _algorithm.newNonce();
        final box = await _algorithm.encrypt(
          plain,
          secretKey: secretKey,
          nonce:     nonce,
        );

        final ok = await UploadService.uploadChunk(
          uploadId:   uploadId,
          chunkIndex: i,
          cipherChunk: Uint8List.fromList(box.cipherText),
          nonce:       Uint8List.fromList(nonce),
          mac:         Uint8List.fromList(box.mac.bytes),
        );
        if (!ok) throw Exception("Network error on chunk $i");

        _setProgress(item, (i + 1) / totalChunks);
      }
    } catch (e) {
      return const _Result(_Outcome.problem, "Connection dropped. Upload paused, will resume next time.");
    } finally {
      await raf.close();
    }
    if (!_stillHere) return _Result.stopped;

    // Build + upload the client-signed integrity manifest BEFORE commit. The
    // server refuses to commit a file without it, so download is always
    // verifiable end to end. Hashes are read from the source file, so this is
    // resume-safe even if some chunks were uploaded in an earlier session.
    final integrityOk = await IntegrityService.buildAndUpload(
      fileId: uploadId,
      file: file,
      chunkSize: chunkSize,
    );
    if (!integrityOk) {
      return const _Result(_Outcome.problem, "Couldn't seal the file's integrity manifest. Will retry on resume.");
    }

    final committed = await UploadService.finishUpload(uploadId: uploadId);
    if (!committed) {
      return const _Result(_Outcome.problem, "Final commit failed. Will resume on next attempt.");
    }

    await PendingUploads.clearActive();
    return _Result.done;
  }

  /// Takes a file off the list, and off what is kept for the next resume.
  Future<void> _remove(UploadItem item) async {
    if (!_queue.remove(item.path)) return;
    setState(() {});
    final pending = await PendingUploads.load();
    if (item.uploadId != null && pending.activeId == item.uploadId) await PendingUploads.clearActive();
    await PendingUploads.setWaiting(_queue.waitingPaths());
  }

  Widget _statusIcon(UploadItem item) {
    final removable = !_isUploading && (item.status == UploadStatus.waiting || item.status == UploadStatus.failed);
    if (removable) {
      return IconButton(
        tooltip: "Remove ${item.name}",
        icon: const Icon(Icons.close_rounded, color: SilvoraColors.textSecondary, size: 20),
        onPressed: () => _remove(item),
      );
    }
    switch (item.status) {
      case UploadStatus.done:
        return const Icon(Icons.check_circle_rounded, color: SilvoraColors.success, size: 20);
      case UploadStatus.failed:
        return const Icon(Icons.error_outline_rounded, color: SilvoraColors.error, size: 20);
      case UploadStatus.uploading:
        return Text(
          "${(item.progress * 100).toStringAsFixed(0)}%",
          style: const TextStyle(color: SilvoraColors.primaryLight, fontWeight: FontWeight.w600, fontSize: 12),
        );
      case UploadStatus.waiting:
        return const Icon(Icons.schedule_rounded, color: SilvoraColors.textMuted, size: 20);
    }
  }

  Widget _fileRow(UploadItem item) {
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: SilvoraColors.border)),
      ),
      child: Row(
        children: [
          const Icon(Icons.insert_drive_file_outlined, color: SilvoraColors.textSecondary, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: SilvoraColors.textPrimary, fontSize: 14, fontWeight: FontWeight.w500),
                ),
                Text(
                  item.problem ?? _formatBytes(item.size),
                  style: TextStyle(
                    color: item.problem != null ? SilvoraColors.error : SilvoraColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _statusIcon(item),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasFiles = !_queue.isEmpty;
    final count = _queue.items.length;
    final current = _current;
    final toSend = _queue.toSend;

    return Scaffold(
      backgroundColor: SilvoraColors.bg,
      appBar: AppBar(
        title: const Text("Secure Upload"),
        leading: const BackButton(color: SilvoraColors.textSecondary),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 32.0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [

                // ── Pick Area ──────────────────────────────
                GestureDetector(
                  onTap: _isUploading ? null : _pickFiles,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    padding: const EdgeInsets.all(32),
                    decoration: BoxDecoration(
                      color: SilvoraColors.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: !hasFiles
                            ? SilvoraColors.border
                            : SilvoraColors.primary.withValues(alpha: 0.5),
                        width: 1.5,
                      ),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          !hasFiles ? Icons.folder_open_outlined : Icons.file_copy_rounded,
                          size: 64,
                          color: !hasFiles ? SilvoraColors.textMuted : SilvoraColors.primaryLight,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          !hasFiles
                              ? 'No file selected'
                              : (count == 1 ? _queue.items.first.name : "$count files"),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: !hasFiles ? FontWeight.normal : FontWeight.w600,
                            color: !hasFiles ? SilvoraColors.textMuted : SilvoraColors.textPrimary,
                          ),
                        ),
                        if (hasFiles) ...[
                          const SizedBox(height: 6),
                          Text(
                            _formatBytes(_queue.totalBytes),
                            style: const TextStyle(color: SilvoraColors.textSecondary, fontSize: 13),
                          ),
                        ],
                        if (!_isUploading) ...[
                          const SizedBox(height: 12),
                          Text(
                            !hasFiles ? "Tap to browse files (pick one or several)" : "Tap to add more files",
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: SilvoraColors.primaryLight, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                // ── The files, each with what is happening to it ──
                if (hasFiles) ...[
                  const SizedBox(height: 16),
                  Container(
                    decoration: BoxDecoration(
                      color: SilvoraColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: SilvoraColors.border),
                    ),
                    child: Column(children: [for (final item in _queue.items) _fileRow(item)]),
                  ),
                ],
                const SizedBox(height: 32),

                // ── Security Badge ─────────────────────────
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: SilvoraColors.primaryGlow,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: SilvoraColors.borderFocus),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.shield_rounded, color: SilvoraColors.primaryLight, size: 20),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          "Zero-Knowledge · XChaCha20 · HKDF-SHA256",
                          style: TextStyle(
                            color: SilvoraColors.primaryLight,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // ── Progress / Button ─────────────────────
                if (_isUploading && current != null) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: current.progress,
                      minHeight: 10,
                      backgroundColor: SilvoraColors.surface,
                      valueColor: const AlwaysStoppedAnimation<Color>(SilvoraColors.primary),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    "${count > 1 ? "File ${_queue.positionOf(current)} of $count · " : ""}"
                    "${(current.progress * 100).toStringAsFixed(1)}% · Encrypting & Transmitting",
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: SilvoraColors.textSecondary,
                      fontWeight: FontWeight.w500,
                      fontSize: 13,
                    ),
                  ),
                ] else ...[
                  ElevatedButton.icon(
                    onPressed: toSend == 0 ? null : _uploadAll,
                    icon: Icon(_queue.count(UploadStatus.failed) > 0 ? Icons.refresh_rounded : Icons.lock_outline),
                    label: Text(
                      _queue.count(UploadStatus.failed) > 0
                          ? (toSend == 1 ? "Retry Upload" : "Retry $toSend Files")
                          : (toSend > 1 ? "Encrypt & Upload $toSend Files" : "Encrypt & Upload to Vault"),
                    ),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
