import 'dart:async';
import 'dart:collection';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'psn_net.dart';

/// Image cache with strict sequential loading using a queue
class ImageCacheService {
  static final ImageCacheService _instance = ImageCacheService._();
  static ImageCacheService get instance => _instance;

  ImageCacheService._();

  final Map<String, Uint8List> _cache = {};
  final Map<String, Completer<Uint8List?>> _pending = {};
  final Queue<_FetchRequest> _queue = Queue();
  final Dio _dio = PsnNet.createDio(
    receiveTimeout: const Duration(seconds: 45),
  );

  /// How many thumbnail requests may be in flight at once.
  static const int _maxConcurrent = 6;

  /// Gap applied *per worker* between its own requests, not globally.
  static const Duration _delayBetweenRequests = Duration(milliseconds: 30);

  int _activeWorkers = 0;

  /// Get image bytes from cache or queue for sequential fetch
  Future<Uint8List?> getImage(String url) async {
    final cacheKey = _getCacheKey(url);

    // Return from cache immediately if available
    if (_cache.containsKey(cacheKey)) {
      return _cache[cacheKey];
    }

    // If already pending, wait for that request
    if (_pending.containsKey(cacheKey)) {
      return _pending[cacheKey]!.future;
    }

    // Create a completer and add to queue
    final completer = Completer<Uint8List?>();
    _pending[cacheKey] = completer;
    _queue.add(
      _FetchRequest(url: url, cacheKey: cacheKey, completer: completer),
    );

    // Start processing queue if not already running
    _startProcessing();

    return completer.future;
  }

  /// Start workers until the concurrency budget is used up or the queue drains.
  ///
  /// The previous implementation was strictly sequential and slept 150 ms
  /// between every request, so showing 50 thumbnails cost at least 7.5 s of
  /// pure waiting and only ever had one request in flight.
  void _startProcessing() {
    while (_queue.isNotEmpty && _activeWorkers < _maxConcurrent) {
      _activeWorkers++;
      unawaited(_worker());
    }
  }

  Future<void> _worker() async {
    try {
      while (true) {
        if (_queue.isEmpty) return;
        final request = _queue.removeFirst();

        final cached = _cache[request.cacheKey];
        if (cached != null) {
          request.completer.complete(cached);
          _pending.remove(request.cacheKey);
          continue;
        }

        final bytes = await _fetchWithRetry(request.url);
        if (bytes != null) {
          _cache[request.cacheKey] = bytes;
          request.completer.complete(bytes);
        } else {
          request.completer.complete(null);
        }
        _pending.remove(request.cacheKey);

        await Future<void>.delayed(_delayBetweenRequests);
      }
    } finally {
      _activeWorkers--;
      if (_queue.isNotEmpty) _startProcessing();
    }
  }

  Future<Uint8List?> _fetchWithRetry(String url) async {
    const maxAttempts = 3;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final response = await _dio.get<List<int>>(
          url,
          options: Options(responseType: ResponseType.bytes),
        );
        final data = response.data;
        if (data != null) return Uint8List.fromList(data);
      } catch (e) {
        if (attempt < maxAttempts) {
          debugPrint(
            'Image fetch failed (attempt $attempt): '
            '${e.toString().split('\n').first}. Retrying...',
          );
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        } else {
          debugPrint('Image fetch failed after $maxAttempts attempts: $e');
        }
      }
    }
    return null;
  }

  String _getCacheKey(String url) {
    final uri = Uri.parse(url);
    return uri.path;
  }

  /// Clear all cached images
  void clearCache() {
    _cache.clear();
  }

  int get cacheSize => _cache.length;
  int get queueSize => _queue.length;
}

class _FetchRequest {
  final String url;
  final String cacheKey;
  final Completer<Uint8List?> completer;

  _FetchRequest({
    required this.url,
    required this.cacheKey,
    required this.completer,
  });
}
