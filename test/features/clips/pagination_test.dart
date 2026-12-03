/// Regression tests for gallery pagination.
///
/// The gallery only ever showed the first ~20 captures because three separate
/// defects stacked up:
///
///   1. `MediaListState.copyWith` assigned `nextCursor: nextCursor` instead of
///      falling back to the current value, so `copyWith(isLoading: true)` —
///      the first line of `loadMore()` — wiped the cursor every time.
///   2. `loadMore()` was never called: the grid had no scroll listener.
///   3. The request sent the cursor as `cursorMark`, a parameter the server
///      ignores, so every "next page" was really page 1 again.
///
/// There was also a fourth: `refreshInBackground()` replaced the state with a
/// fresh page 1 every two minutes, discarding anything the user had scrolled to.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:psclips/core/services/psn_media_service.dart';
import 'package:psclips/features/auth/data/token_model.dart';
import 'package:psclips/features/auth/providers/auth_provider.dart';
import 'package:psclips/features/clips/data/media_gallery_response.dart';
import 'package:psclips/features/clips/data/media_item.dart';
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

/// Serves canned pages keyed by cursor and records every request.
class FakeMediaService implements PsnMediaService {
  final Map<String?, MediaGalleryResponse> pages;
  final Duration delay;
  final List<String?> requestedCursors = [];

  FakeMediaService(this.pages, {this.delay = Duration.zero});

  @override
  Future<MediaGalleryResult> getMediaGallery({
    required String accessToken,
    String? cursor,
    int limit = 20,
  }) async {
    requestedCursors.add(cursor);
    if (delay > Duration.zero) await Future.delayed(delay);
    final page = pages[cursor];
    if (page == null) throw PsnMediaException('Unexpected cursor $cursor');
    return MediaGalleryResult(
      response: page,
      cookies: const CloudFrontCookies(
        keyPairId: 'k',
        signature: 's',
        policy: 'p',
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeAuth extends Auth {
  @override
  Future<AuthState> build() async => Authenticated(
    PsnTokens(
      accessToken: 'fake',
      refreshToken: 'fake',
      expiresAt: DateTime.now().add(const Duration(hours: 1)),
      refreshExpiresAt: DateTime.now().add(const Duration(days: 60)),
    ),
  );

  @override
  Future<PsnTokens?> getValidTokens() async => PsnTokens(
    accessToken: 'fake',
    refreshToken: 'fake',
    expiresAt: DateTime.now().add(const Duration(hours: 1)),
    refreshExpiresAt: DateTime.now().add(const Duration(days: 60)),
  );

  @override
  Future<void> logout() async {}
}

ProviderContainer makeContainer(FakeMediaService service) {
  final container = ProviderContainer(
    overrides: [
      psnMediaServiceProvider.overrideWithValue(service),
      authProvider.overrideWith(FakeAuth.new),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> warmUp(ProviderContainer container) async {
  container.listen(mediaListProvider, (_, _) {}, fireImmediately: true);
  await container.read(mediaListProvider.future);
}

void main() {
  group('MediaListState.copyWith', () {
    test('preserves nextCursor when not passed (defect 1)', () {
      const before = MediaListState(nextCursor: 'C1');
      final after = before.copyWith(isLoading: true);

      expect(after.nextCursor, 'C1');
      expect(after.isLoading, isTrue);
    });

    test('can replace or clear the cursor explicitly', () {
      const before = MediaListState(nextCursor: 'C1');
      expect(before.copyWith(nextCursor: 'C2').nextCursor, 'C2');
      expect(before.copyWith(clearNextCursor: true).nextCursor, isNull);
    });

    test('preserves items when not passed', () {
      final before = MediaListState(items: [buildItem('A')]);
      expect(before.copyWith(isLoading: true).items, hasLength(1));
    });

    test('can clear a sticky error', () {
      const before = MediaListState(error: 'boom');
      expect(before.copyWith(clearError: true).error, isNull);
    });
  });

  group('hasMore / normalizeCursor', () {
    test('no cursor means no more pages', () {
      expect(const MediaListState().hasMore, isFalse);
    });

    test('the -1 sentinel means no more pages', () {
      expect(const MediaListState(nextCursor: '-1').hasMore, isFalse);
      expect(MediaListState.normalizeCursor('-1'), isNull);
    });

    test('a real cursor means another page exists', () {
      expect(const MediaListState(nextCursor: 'C1').hasMore, isTrue);
      expect(MediaListState.normalizeCursor('C1'), 'C1');
    });

    test('empty cursor normalises to null', () {
      expect(MediaListState.normalizeCursor(''), isNull);
      expect(MediaListState.normalizeCursor(null), isNull);
    });
  });

  group('loadMore', () {
    test('appends the next page and follows the cursor', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A')],
          nextCursorMark: 'C1',
        ),
        'C1': MediaGalleryResponse(
          ugcDocument: [buildItem('B')],
          nextCursorMark: '-1',
        ),
      });
      final container = makeContainer(service);
      await warmUp(container);

      await container.read(mediaListProvider.notifier).loadMore();

      final state = container.read(mediaListProvider).value!;
      expect(state.items.map((e) => e.id), ['A', 'B']);
      expect(service.requestedCursors, [null, 'C1']);
      expect(state.hasMore, isFalse);
    });

    test('walks every page until the -1 sentinel', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A')],
          nextCursorMark: 'C1',
        ),
        'C1': MediaGalleryResponse(
          ugcDocument: [buildItem('B')],
          nextCursorMark: 'C2',
        ),
        'C2': MediaGalleryResponse(
          ugcDocument: [buildItem('C')],
          nextCursorMark: '-1',
        ),
      });
      final container = makeContainer(service);
      await warmUp(container);

      final notifier = container.read(mediaListProvider.notifier);
      await notifier.loadMore();
      await notifier.loadMore();

      expect(
        container.read(mediaListProvider).value!.items.map((e) => e.id),
        ['A', 'B', 'C'],
      );
      expect(service.requestedCursors, [null, 'C1', 'C2']);
    });

    test('does not repeat a page when called concurrently', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A')],
          nextCursorMark: 'C1',
        ),
        'C1': MediaGalleryResponse(
          ugcDocument: [buildItem('B')],
          nextCursorMark: '-1',
        ),
      }, delay: const Duration(milliseconds: 40));
      final container = makeContainer(service);
      await warmUp(container);

      // A scroll listener firing several times in one frame.
      final notifier = container.read(mediaListProvider.notifier);
      await Future.wait([
        notifier.loadMore(),
        notifier.loadMore(),
        notifier.loadMore(),
      ]);

      expect(service.requestedCursors, [null, 'C1']);
      final state = container.read(mediaListProvider).value!;
      expect(state.items.map((e) => e.id), ['A', 'B']);
      expect(state.isLoading, isFalse);
    });

    test('a repeated entry across a page boundary is not duplicated', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A'), buildItem('B')],
          nextCursorMark: 'C1',
        ),
        'C1': MediaGalleryResponse(
          // 'B' repeats, which the API can do when captures land mid-walk.
          ugcDocument: [buildItem('B'), buildItem('C')],
          nextCursorMark: '-1',
        ),
      });
      final container = makeContainer(service);
      await warmUp(container);

      await container.read(mediaListProvider.notifier).loadMore();

      expect(
        container.read(mediaListProvider).value!.items.map((e) => e.id),
        ['A', 'B', 'C'],
      );
    });

    test('stops on a cursor that yields nothing new', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A')],
          nextCursorMark: 'C1',
        ),
        'C1': const MediaGalleryResponse(
          ugcDocument: [],
          nextCursorMark: 'C1',
        ),
      });
      final container = makeContainer(service);
      await warmUp(container);

      final notifier = container.read(mediaListProvider.notifier);
      await notifier.loadMore();
      await notifier.loadMore();

      final state = container.read(mediaListProvider).value!;
      expect(state.items.map((e) => e.id), ['A']);
      // Must not spin forever on a stuck cursor.
      expect(service.requestedCursors.length, lessThan(5));
    });
  });

  group('refreshInBackground (defect 4)', () {
    test('keeps already-loaded pages and prepends new captures', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A'), buildItem('B')],
          nextCursorMark: 'C1',
        ),
        'C1': MediaGalleryResponse(
          ugcDocument: [buildItem('C')],
          nextCursorMark: '-1',
        ),
      });
      final container = makeContainer(service);
      await warmUp(container);

      final notifier = container.read(mediaListProvider.notifier);
      await notifier.loadMore();
      expect(
        container.read(mediaListProvider).value!.items.map((e) => e.id),
        ['A', 'B', 'C'],
      );

      // A new capture appears at the top of page 1.
      service.pages[null] = MediaGalleryResponse(
        ugcDocument: [buildItem('NEW'), buildItem('A'), buildItem('B')],
        nextCursorMark: 'C1',
      );

      await notifier.refreshInBackground();

      expect(
        container.read(mediaListProvider).value!.items.map((e) => e.id),
        ['NEW', 'A', 'B', 'C'],
        reason: 'the new item is prepended and previously loaded pages survive',
      );
    });

    test('leaves state untouched when nothing is new', () async {
      final service = FakeMediaService({
        null: MediaGalleryResponse(
          ugcDocument: [buildItem('A')],
          nextCursorMark: 'C1',
        ),
        'C1': MediaGalleryResponse(
          ugcDocument: [buildItem('B')],
          nextCursorMark: '-1',
        ),
      });
      final container = makeContainer(service);
      await warmUp(container);

      final notifier = container.read(mediaListProvider.notifier);
      await notifier.loadMore();

      await notifier.refreshInBackground();

      expect(
        container.read(mediaListProvider).value!.items.map((e) => e.id),
        ['A', 'B'],
      );
    });
  });
}
