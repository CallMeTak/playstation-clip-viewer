import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/image_cache_service.dart';
import '../../../core/services/logger_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../settings/presentation/settings_screen.dart';
import '../providers/media_provider.dart';
import 'media_grid_item.dart';
import 'detail_screen.dart';

/// Interval for background auto-refresh
const _autoRefreshInterval = Duration(minutes: 2);

/// How close to the bottom (in pixels) triggers loading the next page.
const _loadMoreThreshold = 600.0;

class GalleryScreen extends ConsumerStatefulWidget {
  const GalleryScreen({super.key});

  @override
  ConsumerState<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends ConsumerState<GalleryScreen> {
  Timer? _autoRefreshTimer;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _startAutoRefresh();
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// Request the next page when the user nears the end of the grid.
  ///
  /// Nothing called `loadMore()` before, so pages beyond the first could never
  /// be reached no matter how far the user scrolled.
  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - _loadMoreThreshold) {
      ref.read(mediaListProvider.notifier).loadMore();
    }
  }

  void _startAutoRefresh() {
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = Timer.periodic(_autoRefreshInterval, (_) {
      ref.read(mediaListProvider.notifier).refreshInBackground();
    });
  }

  @override
  Widget build(BuildContext context) {
    final mediaState = ref.watch(mediaListProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('PS Clips'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (context) => const SettingsScreen(),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () {
              // Clear image cache and reload
              ImageCacheService.instance.clearCache();
              ref.read(mediaListProvider.notifier).refresh();
            },
          ),
          // Logout button
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Logout',
            onPressed: () => ref.read(authProvider.notifier).logout(),
          ),
        ],
      ),
      body: mediaState.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stack) => Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline, size: 60, color: Colors.red),
              const SizedBox(height: 16),
              Text(
                'Something went wrong',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  error.toString().replaceAll('Exception: ', ''),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: () => ref.read(mediaListProvider.notifier).refresh(),
                icon: const Icon(Icons.refresh),
                label: const Text('Try Again'),
              ),
            ],
          ),
        ),
        data: (state) {
          if (state.items.isEmpty && state.error == null) {
            return RefreshIndicator(
              onRefresh: () async {
                ImageCacheService.instance.clearCache();
                await ref.read(mediaListProvider.notifier).refresh();
              },
              child: Stack(
                children: [
                  ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: const [
                      SizedBox(height: 200), // Push content down
                    ],
                  ),
                  Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.photo_library_outlined,
                          size: 80,
                          color: Colors.grey,
                        ),
                        const SizedBox(height: 24),
                        Text(
                          'No clips found',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Pull to refresh or check back later',
                          style: TextStyle(color: Colors.grey),
                        ),
                        const SizedBox(height: 24),
                        FilledButton.tonalIcon(
                          onPressed: () =>
                              ref.read(mediaListProvider.notifier).refresh(),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Refresh Now'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }

          if (state.error != null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      size: 60,
                      color: Colors.orange,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Unable to load clips',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      state.error.toString(),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        FilledButton.icon(
                          onPressed: () =>
                              ref.read(mediaListProvider.notifier).refresh(),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                        const SizedBox(width: 16),
                        OutlinedButton.icon(
                          onPressed: () async {
                            // Open log file logic
                            final logger = ref.read(loggerServiceProvider);
                            final path = await logger.getLogFilePath();
                            if (path != null) {
                              // Open explorer with file selected
                              final result = await Process.run('explorer.exe', [
                                '/select,',
                                path,
                              ]);
                              if (result.exitCode != 0) {
                                // Fallback: just open the folder
                                // Not critical if fails
                              }
                            }
                          },
                          icon: const Icon(Icons.description),
                          label: const Text('Open Log'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: () async {
              ImageCacheService.instance.clearCache();
              await ref.read(mediaListProvider.notifier).refresh();
            },
            child: GridView.builder(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(8),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                childAspectRatio: 16 / 9,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              // One extra slot renders the loading / end-of-list footer.
              itemCount: state.items.length + 1,
              itemBuilder: (context, index) {
                if (index >= state.items.length) {
                  return _GalleryFooter(
                    isLoading: state.isLoading,
                    hasMore: state.hasMore,
                    itemCount: state.items.length,
                  );
                }
                final item = state.items[index];
                return MediaGridItem(
                  item: item,
                  onTap: () {
                    final cookies = ref.read(cloudFrontCookiesProvider);
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (context) =>
                            DetailScreen(item: item, cookies: cookies),
                      ),
                    );
                  },
                );
              },
            ),
          );
        },
      ),
    );
  }
}


/// Footer cell: a spinner while a page is loading, otherwise an end marker.
class _GalleryFooter extends StatelessWidget {
  final bool isLoading;
  final bool hasMore;
  final int itemCount;

  const _GalleryFooter({
    required this.isLoading,
    required this.hasMore,
    required this.itemCount,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const Center(
        child: SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (!hasMore && itemCount > 0) {
      return Center(
        child: Text(
          '$itemCount items — end of library',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    // Idle with more available: the scroll listener will request it.
    return const SizedBox.shrink();
  }
}
