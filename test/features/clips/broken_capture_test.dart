/// Tests for detecting captures whose upload never completed.
///
/// Grounded in a live 444-capture account dump:
///   * 444 entries, 444 distinct ids, 444 distinct preview URLs — the server
///     does not repeat entries, so identity is simply the id.
///   * exactly 3 entries carried `transcodeStatus = error`,
///     `cloudStatus = error`, `transcodeError = "upload aborted"`, and a full
///     scan of `/ugc/{id}/url` returned 404 for precisely those 3.
///
/// Those entries still carry `screenshotUrl` / `smallPreviewImage` strings, so
/// checking URLs alone cannot detect them — they render as tiles that never
/// load. That was the reported "broken tile".
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:psclips/features/clips/data/media_item.dart';
import 'package:psclips/features/clips/providers/media_provider.dart';

MediaItem capture({
  required String id,
  String? transcodeStatus,
  String? cloudStatus,
  String? transcodeError,
}) {
  return MediaItem(
    id: id,
    title: 'Grand Theft Auto VI_20261202222624',
    scePlatform: 'ps5',
    sceTitleName: 'Grand Theft Auto VI',
    uploadDate: '2026-12-02T14:26:31.093Z',
    ugcType: MediaType.screenshot,
    smallPreviewImage:
        'https://d1jbbh20jxa2st.cloudfront.net/$id/smallPreviewImage.jpg',
    largePreviewImage:
        'https://d1jbbh20jxa2st.cloudfront.net/$id/largePreviewImage.jpg',
    screenshotUrl:
        'https://d1jbbh20jxa2st.cloudfront.net/$id/screenshotUrl.jpg',
    fileSize: 7436875,
    transcodeStatus: transcodeStatus,
    cloudStatus: cloudStatus,
    transcodeError: transcodeError,
  );
}

/// The exact shape of an aborted upload from the live data.
MediaItem aborted({String id = 'psnd753af9c68b8426d9a7ba4ae9fddc5ac'}) {
  return capture(
    id: id,
    transcodeStatus: 'error',
    cloudStatus: 'error',
    transcodeError: 'upload aborted',
  );
}

MediaItem healthy({String id = 'psn9471fa1351ae446d9d877c481fe9ed1d'}) {
  return capture(
    id: id,
    transcodeStatus: 'complete',
    cloudStatus: 'active',
  );
}

void main() {
  group('hasUsableAsset', () {
    test('accepts a completed upload', () {
      expect(hasUsableAsset(healthy()), isTrue);
    });

    test('rejects an aborted upload even though its URLs look valid', () {
      final item = aborted();
      // This is the crux: the URLs are present and well-formed.
      expect(item.screenshotUrl, isNotNull);
      expect(item.smallPreviewImage.trim(), isNotEmpty);

      expect(hasUsableAsset(item), isFalse);
    });

    test('rejects on transcodeStatus error alone', () {
      expect(
        hasUsableAsset(
          capture(id: 'x', transcodeStatus: 'error', cloudStatus: 'active'),
        ),
        isFalse,
      );
    });

    test('rejects on cloudStatus error alone', () {
      expect(
        hasUsableAsset(
          capture(id: 'x', transcodeStatus: 'complete', cloudStatus: 'error'),
        ),
        isFalse,
      );
    });

    test('accepts when the fields are absent', () {
      // Older responses may omit them; do not hide content on a missing signal.
      expect(hasUsableAsset(capture(id: 'legacy')), isTrue);
    });
  });

  group('stripBrokenCaptures', () {
    test('keeps every healthy capture and drops only the aborted one', () {
      final page = [
        healthy(id: 'psn1'),
        healthy(id: 'psn2'),
        aborted(id: 'psnBROKEN'),
        healthy(id: 'psn3'),
        healthy(id: 'psn4'),
      ];

      final kept = stripBrokenCaptures(page);

      expect(kept.map((e) => e.id), ['psn1', 'psn2', 'psn3', 'psn4']);
      // Neighbours must be untouched: the aborted entry sitting between two
      // good ones is what made the gallery look like it repeated an image.
      expect(kept.where((e) => e.id == 'psn2'), hasLength(1));
      expect(kept.where((e) => e.id == 'psn3'), hasLength(1));
    });

    test('leaves a clean page untouched', () {
      final page = [healthy(id: 'a'), healthy(id: 'b')];
      expect(stripBrokenCaptures(page), hasLength(2));
    });

    test('handles an empty page', () {
      expect(stripBrokenCaptures([]), isEmpty);
    });
  });

  group('countBrokenCaptures', () {
    test('counts only the aborted entries', () {
      final page = [
        healthy(id: 'a'),
        aborted(id: 'b'),
        aborted(id: 'c'),
        healthy(id: 'd'),
      ];
      expect(countBrokenCaptures(page), 2);
    });

    test('returns 0 for a clean page', () {
      expect(countBrokenCaptures([healthy(id: 'a')]), 0);
    });
  });
}
