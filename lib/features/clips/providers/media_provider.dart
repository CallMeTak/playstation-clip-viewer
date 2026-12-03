import 'package:riverpod_annotation/riverpod_annotation.dart';
import '../../../core/services/psn_media_service.dart';
import '../../../core/services/logger_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../data/media_item.dart';

part 'media_provider.g.dart';

/// Media service provider
@Riverpod(keepAlive: true)
PsnMediaService psnMediaService(Ref ref) {
  return PsnMediaService();
}

/// CloudFront cookies provider - stores cookies from last API call
@Riverpod(keepAlive: true)
class CloudFrontCookiesNotifier extends _$CloudFrontCookiesNotifier {
  @override
  CloudFrontCookies? build() => null;

  void setCookies(CloudFrontCookies? cookies) {
    state = cookies;
  }
}

/// State for paginated media list
class MediaListState {
  final List<MediaItem> items;
  final String? nextCursor;
  final bool isLoading;
  final String? error;

  const MediaListState({
    this.items = const [],
    this.nextCursor,
    this.isLoading = false,
    this.error,
  });

  MediaListState copyWith({
    List<MediaItem>? items,
    String? nextCursor,
    bool? isLoading,
    String? error,
    bool clearNextCursor = false,
    bool clearError = false,
  }) {
    return MediaListState(
      items: items ?? this.items,
      // Preserve the cursor unless it is replaced or explicitly cleared.
      // The previous version assigned `nextCursor` directly, so every
      // `copyWith(isLoading: true)` silently dropped it — which is why
      // pagination could never advance past the first page.
      nextCursor: clearNextCursor ? null : (nextCursor ?? this.nextCursor),
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }

  /// Whether another page is available. PSN signals exhaustion with the
  /// sentinel `-1` rather than by omitting the cursor.
  bool get hasMore => nextCursor != null && nextCursor != '-1';

  static String? normalizeCursor(String? cursor) {
    if (cursor == null || cursor.isEmpty || cursor == '-1') return null;
    return cursor;
  }
}

/// Media list notifier with pagination
@Riverpod(keepAlive: true)
class MediaList extends _$MediaList {
  @override
  Future<MediaListState> build() async {
    return _fetchInitialPage();
  }

  Future<MediaListState> _fetchInitialPage() async {
    // Check for valid tokens (and refresh if needed)
    try {
      final tokens = await ref.read(authProvider.notifier).getValidTokens();

      if (tokens == null) {
        return const MediaListState(error: 'Not authenticated');
      }

      final mediaService = ref.read(psnMediaServiceProvider);
      final result = await mediaService.getMediaGallery(
        accessToken: tokens.accessToken,
      );

      // Store the CloudFront cookies for image requests
      ref.read(cloudFrontCookiesProvider.notifier).setCookies(result.cookies);

      return MediaListState(
        items: result.response.ugcDocument,
        nextCursor: MediaListState.normalizeCursor(
          result.response.nextCursorMark,
        ),
      );
    } catch (e, stack) {
      final logger = ref.read(loggerServiceProvider);
      logger.logError('Error fetching initial media page', e, stack);
      return MediaListState(error: e.toString());
    }
  }

  /// Load the next page.
  ///
  /// Safe to call from a scroll listener: it returns immediately while a
  /// request is in flight or once the gallery is exhausted.
  Future<void> loadMore() async {
    final currentState = state.value;
    if (currentState == null || currentState.isLoading || !currentState.hasMore) {
      return;
    }

    final cursor = currentState.nextCursor;

    state = AsyncValue.data(currentState.copyWith(isLoading: true));

    try {
      // Check for valid tokens (and refresh if needed)
      final tokens = await ref.read(authProvider.notifier).getValidTokens();
      if (tokens == null) {
        // Clearing the flag matters: otherwise the spinner never resolves and
        // no further page can ever be requested.
        state = AsyncValue.data(
          currentState.copyWith(isLoading: false, error: 'Not authenticated'),
        );
        return;
      }

      final mediaService = ref.read(psnMediaServiceProvider);
      final result = await mediaService.getMediaGallery(
        accessToken: tokens.accessToken,
        cursor: cursor,
      );

      // Update cookies (they may refresh)
      ref.read(cloudFrontCookiesProvider.notifier).setCookies(result.cookies);

      // Drop ids we already hold: the API can repeat an entry across a page
      // boundary when new captures land mid-pagination.
      final seen = currentState.items.map((e) => e.id).toSet();
      final merged = [...currentState.items];
      for (final item in result.response.ugcDocument) {
        if (seen.add(item.id)) merged.add(item);
      }

      final next = MediaListState.normalizeCursor(
        result.response.nextCursorMark,
      );
      // A page that yields nothing new with an unchanged cursor would loop
      // forever; treat that as the end.
      final stalled = merged.length == currentState.items.length && next == cursor;

      state = AsyncValue.data(
        MediaListState(
          items: merged,
          nextCursor: stalled ? null : next,
        ),
      );
    } catch (e, stack) {
      final logger = ref.read(loggerServiceProvider);
      logger.logError('Error loading more media', e, stack);

      state = AsyncValue.data(
        currentState.copyWith(isLoading: false, error: e.toString()),
      );
    }
  }

  /// Refresh from start (shows loading)
  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = AsyncValue.data(await _fetchInitialPage());
  }

  /// Background refresh - fetches new data without showing loading state
  /// Pick up newly uploaded captures without disturbing what the user has
  /// already scrolled through.
  ///
  /// The previous implementation replaced the whole state with page 1, so the
  /// 2-minute auto-refresh threw away every page loaded by scrolling and
  /// snapped the grid back to ~20 items. Now only the first page is re-fetched
  /// and genuinely new captures are merged in front of the existing list.
  Future<void> refreshInBackground() async {
    final currentState = state.value;
    if (currentState == null || currentState.isLoading) return;

    try {
      final tokens = await ref.read(authProvider.notifier).getValidTokens();
      if (tokens == null) return;

      final mediaService = ref.read(psnMediaServiceProvider);
      final result = await mediaService.getMediaGallery(
        accessToken: tokens.accessToken,
      );
      ref.read(cloudFrontCookiesProvider.notifier).setCookies(result.cookies);

      final fresh = result.response.ugcDocument;
      if (fresh.isEmpty) return;

      final seen = currentState.items.map((e) => e.id).toSet();
      final additions = <MediaItem>[];
      for (final item in fresh) {
        if (seen.add(item.id)) additions.add(item);
      }
      // Nothing new: keep the list (and the user's scroll position) intact.
      if (additions.isEmpty) return;

      // New captures are the newest, so they belong at the top. Keep the
      // existing cursor, which still points past the pages already loaded.
      state = AsyncValue.data(
        MediaListState(
          items: [...additions, ...currentState.items],
          nextCursor: currentState.nextCursor,
        ),
      );
    } catch (e, stack) {
      final logger = ref.read(loggerServiceProvider);
      logger.logError('Background refresh failed', e, stack);
    }
  }
}
