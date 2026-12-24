import 'dart:async';

import 'package:dwo_desktop/app_shell/image_cache.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('image budget bounds retained bytes without disabling the LRU', () {
    final cache = ImageCache();
    final entries = cache.maximumSize;

    configureDwoImageCache(cache);

    expect(cache.maximumSizeBytes, 64 * 1024 * 1024);
    expect(cache.maximumSize, entries);
    expect(cache.maximumSize, greaterThan(0));
  });

  test('shrinking the budget retains recent and live images', () async {
    final cache = ImageCache();
    // Clones share one backing image but each cache entry accounts for 24 MiB.
    final image = await createTestImage(width: 3072, height: 2048);
    final listener = ImageStreamListener((info, _) => info.dispose());
    ImageStreamCompleter? visible;
    addTearDown(() {
      visible?.removeListener(listener);
      cache.clear();
      cache.clearLiveImages();
      image.dispose();
    });

    Future<ImageStreamCompleter> insert(int key, {bool live = false}) async {
      final decoded = Completer<ImageInfo>();
      final stream = cache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(decoded.future),
      )!;
      if (live) stream.addListener(listener);
      decoded.complete(ImageInfo(image: image.clone()));
      await Future<void>.delayed(Duration.zero);
      return stream;
    }

    visible = await insert(1, live: true);
    final recent = await insert(2);
    final newest = await insert(3);
    expect(cache.currentSizeBytes, 72 * 1024 * 1024);

    configureDwoImageCache(cache);

    expect(cache.currentSizeBytes, 48 * 1024 * 1024);
    expect(cache.statusForKey(1).keepAlive, isFalse);
    expect(cache.statusForKey(1).live, isTrue);
    expect(
      cache.putIfAbsent(2, () => throw StateError('Unexpected re-decode')),
      same(recent),
    );
    expect(
      cache.putIfAbsent(3, () => throw StateError('Unexpected re-decode')),
      same(newest),
    );
    expect(
      cache.putIfAbsent(1, () => throw StateError('Visible image lost')),
      same(visible),
    );
    expect(cache.currentSizeBytes, lessThanOrEqualTo(dwoImageCacheMaxBytes));
  });
}
