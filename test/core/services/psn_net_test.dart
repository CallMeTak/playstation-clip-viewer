/// Tests for the networking defaults introduced to stop downloads hanging.
///
/// The clients used to be bare `Dio()` with no timeouts. On a half-open socket
/// that meant waiting forever, which presented as "a few-MB screenshot takes
/// minutes". A black-hole socket (accepts, never responds) reproduces that
/// exactly: an unconfigured client hangs, a configured one fails fast.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:psclips/core/services/psn_net.dart';

/// Accepts connections and then never says anything.
Future<ServerSocket> startBlackHole() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((socket) {
    // Deliberately never respond, never close.
  });
  return server;
}

void main() {
  group('PsnNet timeouts', () {
    test('connect timeout is short enough to abandon a dead socket', () {
      // PSN's edge answers well under a second when healthy.
      expect(PsnNet.connectTimeout.inSeconds, greaterThan(5));
      expect(PsnNet.connectTimeout.inSeconds, lessThanOrEqualTo(20));
    });

    test('download idle timeout allows large clips but not infinite hangs', () {
      expect(PsnNet.downloadIdleTimeout.inMinutes, greaterThanOrEqualTo(2));
      expect(PsnNet.downloadIdleTimeout.inMinutes, lessThanOrEqualTo(15));
    });
  });

  group('PsnNet.createDio', () {
    test('applies timeouts to the base options', () {
      final dio = PsnNet.createDio();
      expect(dio.options.connectTimeout, PsnNet.connectTimeout);
      expect(dio.options.receiveTimeout, PsnNet.receiveTimeout);
      expect(dio.options.sendTimeout, isNotNull);
    });

    test('honours a receive-timeout override', () {
      final dio = PsnNet.createDio(receiveTimeout: PsnNet.downloadIdleTimeout);
      expect(dio.options.receiveTimeout, PsnNet.downloadIdleTimeout);
    });

    test('can be constructed with an explicit proxy', () {
      final dio = PsnNet.createDio(proxy: 'http://127.0.0.1:7897');
      expect(dio.options.connectTimeout, PsnNet.connectTimeout);
    });
  });

  group('a stalled connection', () {
    late ServerSocket server;
    late String url;

    setUp(() async {
      server = await startBlackHole();
      url = 'http://127.0.0.1:${server.port}/blackhole';
    });

    tearDown(() async {
      await server.close();
    });

    test(
      'fails fast instead of hanging forever',
      () async {
        final dio = PsnNet.createDio(
          receiveTimeout: const Duration(seconds: 2),
        );

        final sw = Stopwatch()..start();
        Object? error;
        try {
          await dio.get(url);
        } catch (e) {
          error = e;
        }
        sw.stop();

        expect(error, isNotNull, reason: 'the request must not succeed');
        expect(
          sw.elapsed,
          lessThan(const Duration(seconds: 20)),
          reason: 'must abort near the configured timeout, not minutes later',
        );
      },
      timeout: const Timeout(Duration(seconds: 40)),
    );
  });
}
