/// Widget-level regression test for infinite scroll.
///
/// The state-machine tests prove `loadMore()` works; this one proves the
/// *screen* actually calls it — i.e. that scrolling to the bottom of the grid
/// fetches page 2. Before the fix there was no scroll listener at all, so the
/// app never requested another page no matter how far the user scrolled.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:psclips/core/services/logger_service.dart';
import 'package:psclips/features/clips/data/media_gallery_response.dart';
import 'package:psclips/features/clips/data/media_item.dart';
import 'package:psclips/features/clips/presentation/gallery_screen.dart';
import 'package:psclips/features/clips/providers/media_provider.dart';

MediaItem buildItem(String id) {
  return MediaItem(
    id: id,
    title: 'title',
    scePlatform: 'PS5',
    sceTitleName: 'Game',
    uploadDate: '2026-11-30T10:00:00Z',
    ugcType: MediaType.screenshot,
    smallPreviewImage: 'https://cdn/small_$id.jpg',
    largePreviewImage: 'https://cdn/large_$id.jpg',
    screenshotUrl: 'https://cdn/shot_$id.png',
  );
}

/// Stands in for the real notifier, backed by canned pages.
class FakeMediaList extends MediaList {
  final Map<String?, MediaGalleryResponse> pages;
  final List<String?> requestedCursors = [];

  FakeMediaList(this.pages);

  @override
  Future<MediaListState> build() async => _page(null, const MediaListState());

  Future<MediaListState> _page(String? cursor, MediaListState base) async {
    requestedCursors.add(cursor);
    final response = pages[cursor];
    if (response == null) return base.copyWith(clearNextCursor: true);
    final seen = base.items.map((e) => e.id).toSet();
    final merged = [...base.items];
    for (final item in response.ugcDocument) {
      if (seen.add(item.id)) merged.add(item);
    }
    return MediaListState(
      items: merged,
      nextCursor: MediaListState.normalizeCursor(response.nextCursorMark),
    );
  }

  @override
  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || current.isLoading || !current.hasMore) return;
    state = AsyncValue.data(current.copyWith(isLoading: true));
    final next = await _page(current.nextCursor, current);
    state = AsyncValue.data(next);
  }
}

class _NoopLogger extends LoggerService {
  @override
  Future<void> logError(String m, [dynamic e, StackTrace? s]) async {}
}

Widget harness(FakeMediaList fake) {
  return ProviderScope(
    overrides: [
      mediaListProvider.overrideWith(() => fake),
      loggerServiceProvider.overrideWith((ref) => _NoopLogger()),
      cloudFrontCookiesProvider.overrideWith(CloudFrontCookiesNotifier.new),
    ],
    child: const MaterialApp(home: GalleryScreen()),
  );
}

void main() {
  testWidgets('scrolling to the bottom loads the next page', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fake = FakeMediaList({
      null: MediaGalleryResponse(
        ugcDocument: List.generate(18, (i) => buildItem('P1_$i')),
        nextCursorMark: 'C1',
      ),
      'C1': MediaGalleryResponse(
        ugcDocument: List.generate(18, (i) => buildItem('P2_$i')),
        nextCursorMark: '-1',
      ),
    });

    await tester.pumpWidget(harness(fake));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(fake.requestedCursors, [null], reason: 'only page 1 so far');

    final grid = find.byType(GridView);
    expect(grid, findsOneWidget);

    for (var i = 0; i < 8; i++) {
      await tester.drag(grid, const Offset(0, -1000));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(
      fake.requestedCursors.contains('C1'),
      isTrue,
      reason:
          'scrolling must request page 2; got ${fake.requestedCursors}',
    );

    final state = fake.state.value!;
    expect(state.items.length, 36);
    expect(state.hasMore, isFalse, reason: '-1 means exhausted');
  });

  testWidgets('a -1 cursor stops further requests', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final fake = FakeMediaList({
      null: MediaGalleryResponse(
        ugcDocument: List.generate(18, (i) => buildItem('ONLY_$i')),
        nextCursorMark: '-1',
      ),
    });

    await tester.pumpWidget(harness(fake));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final grid = find.byType(GridView);
    for (var i = 0; i < 5; i++) {
      await tester.drag(grid, const Offset(0, -1000));
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(fake.requestedCursors, [null], reason: 'no page 2 exists');
    expect(fake.state.value!.hasMore, isFalse);
  });
}
