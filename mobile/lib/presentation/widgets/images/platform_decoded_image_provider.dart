import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:immich_mobile/utils/asset_edit_renderer.utils.dart';

class PlatformDecodedImageProvider extends ImageProvider<PlatformDecodedImageProvider> {
  final Uint8List? bytes;
  final String? path;

  const PlatformDecodedImageProvider.memory(Uint8List this.bytes) : path = null;

  const PlatformDecodedImageProvider.file(String this.path) : bytes = null;

  @override
  Future<PlatformDecodedImageProvider> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(PlatformDecodedImageProvider key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(key));

  Future<ImageInfo> _load(PlatformDecodedImageProvider key) async {
    final data = key.bytes ?? await File(key.path!).readAsBytes();
    return ImageInfo(image: await decodeEditableImage(data));
  }

  @override
  bool operator ==(Object other) =>
      other is PlatformDecodedImageProvider && identical(other.bytes, bytes) && other.path == path;

  @override
  int get hashCode => Object.hash(identityHashCode(bytes), path);
}
