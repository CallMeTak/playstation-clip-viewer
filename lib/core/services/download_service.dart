import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import '../../features/clips/data/media_item.dart';
import 'psn_media_service.dart';
import 'psn_net.dart';

class DownloadService {
  Future<void> downloadMedia(
    MediaItem item, {
    CloudFrontCookies? cookies,
    required Function(double progress) onProgress,
    required Function(String path) onSuccess,
    required Function(dynamic error) onError,
  }) async {
    try {
      // 1. Determine suggested filename
      final String extension = item.ugcType == MediaType.video ? 'mp4' : 'jpg';
      // Sanitize title for filename
      final safeTitle = item.sceTitleName.replaceAll(
        RegExp(r'[<>:"/\\|?*]'),
        '',
      );
      final date = item.uploadDate.split('T').first;
      final suggestedName = '$safeTitle - $date.$extension';

      // 2. Pick save location
      final FileSaveLocation? result = await getSaveLocation(
        suggestedName: suggestedName,
        acceptedTypeGroups: [
          XTypeGroup(
            label: item.ugcType == MediaType.video ? 'Video' : 'Image',
            extensions: [extension],
          ),
        ],
      );

      if (result == null) {
        // User canceled
        return;
      }

      final String savePath = result.path;

      // 3. Prepare URL (sign if needed)
      // Use downloadUrl if available, otherwise switch on type
      String downloadUrl =
          item.downloadUrl ??
          (item.ugcType == MediaType.video
              ? item.videoUrl
              : item.screenshotUrl) ??
          item.largePreviewImage;

      if (cookies != null) {
        downloadUrl = cookies.signUrl(downloadUrl);
      }

      // 4. Download file
      await _downloadWithRetry(
        downloadUrl,
        savePath,
        onProgress: onProgress,
      );

      onSuccess(savePath);
    } catch (e) {
      debugPrint('Download error: $e');
      onError(e);
    }
  }
}


extension on DownloadService {
  /// Download to [savePath], retrying a stalled transfer.
  ///
  /// A single attempt previously waited forever on a half-open socket. Each
  /// attempt is bounded by the receive timeout; a stall is retried from
  /// scratch, writing to `.part` first so a partial file is never left under
  /// the real name (which would be mistaken for a completed download).
  Future<void> _downloadWithRetry(
    String url,
    String savePath, {
    required Function(double) onProgress,
    int maxAttempts = 3,
  }) async {
    final dio = PsnNet.createDio(receiveTimeout: PsnNet.downloadIdleTimeout);
    final tempPath = '$savePath.part';

    for (var attempt = 1; ; attempt++) {
      try {
        await dio.download(
          url,
          tempPath,
          onReceiveProgress: (received, total) {
            if (total > 0) onProgress(received / total);
          },
          options: Options(receiveTimeout: PsnNet.downloadIdleTimeout),
        );
        final temp = File(tempPath);
        if (await temp.exists()) await temp.rename(savePath);
        return;
      } catch (e) {
        final temp = File(tempPath);
        if (await temp.exists()) {
          try {
            await temp.delete();
          } catch (_) {
            // Best effort cleanup.
          }
        }
        if (attempt >= maxAttempts) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 500 * attempt));
      }
    }
  }
}
