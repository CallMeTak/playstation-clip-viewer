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

  /// How many captures the server listed but marked as failed uploads, and
  /// which were therefore left out of [items]. Surfaced so the gallery never
  /// shrinks silently.
  final int hiddenBrokenCount;

  const MediaListState({
    this.items = const [],
    this.nextCursor,
    this.isLoading = false,
    this.error,
    this.hiddenBrokenCount = 0,
  });

  MediaListState copyWith({
    List<MediaItem>? items,
    String? nextCursor,
    bool? isLoading,
    String? error,
    int? hiddenBrokenCount,
  }) {
    return MediaListState(
      items: items ?? this.items,
      nextCursor: nextCursor,
      isLoading: isLoading ?? this.isLoading,
      error: error,
      hiddenBrokenCount: hiddenBrokenCount ?? this.hiddenBrokenCount,
    );
  }
}

/// Whether the server considers this capture's file usable.
///
/// Verified against a live account with 444 captures: exactly 3 entries carried
/// `transcodeStatus = error` / `cloudStatus = error` with
/// `transcodeError = "upload aborted"`, and those same 3 were the only ones
/// whose asset URL endpoint answered 404. The list response still supplies
/// `screenshotUrl` and `smallPreviewImage` strings for them, so a URL-only
/// check cannot detect them — they render as tiles that never load.
bool hasUsableAsset(MediaItem item) {
  if (item.transcodeStatus == 'error') return false;
  if (item.cloudStatus == 'error') return false;
  return true;
}

/// Drop captures the server itself has marked as failed uploads.
List<MediaItem> stripBrokenCaptures(List<MediaItem> items) {
  return items.where(hasUsableAsset).toList();
}

/// How many entries in a page are unusable.
int countBrokenCaptures(List<MediaItem> items) {
  return items.where((i) => !hasUsableAsset(i)).length;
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
        nextCursor: result.response.nextCursorMark,
      );
    } catch (e, stack) {
      final logger = ref.read(loggerServiceProvider);
      logger.logError('Error fetching initial media page', e, stack);
      return MediaListState(error: e.toString());
    }
  }

  /// Load next page
  Future<void> loadMore() async {
    final currentState = state.value;
    if (currentState == null ||
        currentState.isLoading ||
        currentState.nextCursor == null) {
      return;
    }

    state = AsyncValue.data(currentState.copyWith(isLoading: true));

    try {
      // Check for valid tokens (and refresh if needed)
      final tokens = await ref.read(authProvider.notifier).getValidTokens();
      if (tokens == null) return;

      final mediaService = ref.read(psnMediaServiceProvider);
      final result = await mediaService.getMediaGallery(
        accessToken: tokens.accessToken,
        cursor: currentState.nextCursor,
      );

      // Update cookies (they may refresh)
      ref.read(cloudFrontCookiesProvider.notifier).setCookies(result.cookies);

      state = AsyncValue.data(
        MediaListState(
          items: [...currentState.items, ...result.response.ugcDocument],
          nextCursor: result.response.nextCursorMark,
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
  Future<void> refreshInBackground() async {
    final currentState = state.value;
    if (currentState == null || currentState.isLoading) return;

    try {
      final newState = await _fetchInitialPage();
      if (newState.error == null) {
        state = AsyncValue.data(newState);
      }
    } catch (e, stack) {
      final logger = ref.read(loggerServiceProvider);
      logger.logError('Background refresh failed', e, stack);
    }
  }
}
