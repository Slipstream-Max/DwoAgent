import 'package:flutter/painting.dart';

const dwoImageCacheMaxBytes = 64 * 1024 * 1024;

void configureDwoImageCache(ImageCache cache) {
  // Keep Flutter's LRU and live-image handling; only bound retained decodes.
  cache.maximumSizeBytes = dwoImageCacheMaxBytes;
}
