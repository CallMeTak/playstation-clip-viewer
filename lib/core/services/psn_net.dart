import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// Networking defaults shared by the app's Dio clients.
///
/// The clients were previously created as bare `Dio()` with no timeouts at all.
/// A half-open socket — which happens routinely on lossy home connections and
/// when a console's CDN edge is slow — was then waited on indefinitely, so a
/// multi-MB screenshot could appear to "take minutes" while it was really stuck
/// on a connection that would never complete.
class PsnNet {
  PsnNet._();

  /// PSN's edge answers well under a second when healthy; beyond this the
  /// connection is dead and worth abandoning so it can be retried.
  static const Duration connectTimeout = Duration(seconds: 15);

  /// Time to first byte for an API call.
  static const Duration receiveTimeout = Duration(seconds: 60);

  /// Whole-file downloads: a large clip on a slow link must not be cut off,
  /// but a silently stalled transfer should still fail eventually.
  static const Duration downloadIdleTimeout = Duration(minutes: 5);

  /// Build a Dio with sane timeouts and connection reuse.
  static Dio createDio({
    String? proxy,
    Duration? receiveTimeout,
    Duration connectTimeout = PsnNet.connectTimeout,
  }) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout ?? PsnNet.receiveTimeout,
        sendTimeout: const Duration(seconds: 30),
      ),
    );

    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient();
        // Dead sockets are the main cause of "it hung for minutes".
        client.connectionTimeout = connectTimeout;
        // Keep connections alive so consecutive captures reuse one TLS
        // handshake. Handshakes to the CDN cost 0.5–4.5s on a poor link and
        // dominate downloads of small screenshots if repeated per file.
        client.idleTimeout = const Duration(seconds: 30);
        if (proxy != null && proxy.trim().isNotEmpty) {
          client.findProxy = (_) => 'PROXY ${proxy.trim()}';
        }
        return client;
      },
    );
    return dio;
  }
}
