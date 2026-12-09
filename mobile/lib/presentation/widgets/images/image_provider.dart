import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:async/async.dart';
import 'package:flutter/widgets.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/loaders/image_request.dart';
import 'package:immich_mobile/infrastructure/loaders/platform_image_decoder.dart';
import 'package:immich_mobile/infrastructure/plugins/plugin_api/viewer/image_pipeline.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/presentation/widgets/images/local_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/platform_decoded_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/remote_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/timeline/constants.dart';
import 'package:logging/logging.dart';

// The provider is also the cache key and can be resolved more than once.
// Keep mutable state per load so cancelling one cannot affect the next load.
class ImageLoader {
  static final _log = Logger('ImageLoader');

  final ImageProvider key;
  bool isCancelled = false;
  bool isFinished = false;
  ImageRequest? request;
  CancelableOperation<ImageInfo?>? cachedOperation;

  ImageLoader(this.key);

  ImageInfo? getInitialImage(ImageProvider provider) {
    final completer = CancelableCompleter<ImageInfo?>();
    final cachedStream = provider.resolve(ImageConfiguration.empty);
    ImageInfo? cachedImage;
    final listener = ImageStreamListener((image, synchronousCall) {
      if (synchronousCall) {
        cachedImage = image;
      }

      if (!completer.isCompleted) {
        completer.complete(image);
      }
    }, onError: completer.completeError);

    cachedStream.addListener(listener);
    if (cachedImage != null) {
      cachedStream.removeListener(listener);
      return cachedImage;
    }

    unawaited(
      completer.operation.valueOrCancellation().whenComplete(() {
        cachedStream.removeListener(listener);
      }),
    );
    cachedOperation = completer.operation;
    return null;
  }

  /// Loads [request]. With a [pipeline] target, the image goes through the plugin image pipeline
  /// (`image.thumbnail` / `image.preview` / `image.full`) when anything hooks that stage; otherwise nothing changes.
  /// A non-final image whose own stage is not processed is shown blurred while [finalStage] is processed, so an
  /// unprocessed image never shows sharp before the processed one.
  Stream<ImageInfo> loadRequest(
    ImageRequest request,
    ImageDecoderCallback decode, {
    required bool isFinal,
    ImagePipelineTarget? pipeline,
    ImageStage? finalStage,
  }) async* {
    if (isCancelled) {
      this.request = null;
      return;
    }

    try {
      var image = await request.load(decode);
      if (isCancelled || image == null) {
        image?.dispose();
        return;
      }
      if (pipeline != null) {
        if (ImagePipeline.isActiveFor(pipeline)) {
          image = await ImagePipeline.apply(pipeline, image);
          if (isCancelled) {
            image.dispose();
            return;
          }
        } else if (!isFinal && finalStage != null && finalStage != pipeline.stage) {
          image = ImagePipeline.pendingPlaceholder(image, finalStage);
        }
      }
      isFinished = isFinal;
      yield image;
    } catch (e, stack) {
      if (isCancelled) {
        return;
      }
      if (isFinal) {
        isFinished = true;
        PaintingBinding.instance.imageCache.evict(key);
        rethrow;
      }
      _log.warning('Non-fatal image load error', e, stack);
    } finally {
      this.request = null;
    }
  }

  /// Loads an animated image. With a [pipeline] target that is processed, the first frame goes through the
  /// pipeline: a replacement is shown as a still image; when it stays unchanged, [reload] provides a fresh request so
  /// the animation starts at its first frame.
  Future<ui.Codec?> loadCodecRequest(
    ImageRequest request, {
    required bool isFinal,
    ImagePipelineTarget? pipeline,
    ImageRequest Function()? reload,
  }) async {
    if (isCancelled) {
      this.request = null;
      return null;
    }

    try {
      var codec = await request.loadCodec();
      if (isCancelled || codec == null) {
        codec?.dispose();
        return null;
      }
      if (pipeline != null && ImagePipeline.isActiveFor(pipeline)) {
        codec = await _processAnimated(codec, pipeline, reload);
        if (isCancelled || codec == null) {
          codec?.dispose();
          return null;
        }
      }
      isFinished = isFinal;
      return codec;
    } catch (e) {
      if (isCancelled) {
        return null;
      }
      if (isFinal) {
        isFinished = true;
        PaintingBinding.instance.imageCache.evict(key);
        rethrow;
      }
      return null;
    } finally {
      this.request = null;
    }
  }

  Future<ui.Codec?> _processAnimated(
    ui.Codec codec,
    ImagePipelineTarget pipeline,
    ImageRequest Function()? reload,
  ) async {
    final frame = await codec.getNextFrame();
    final replaced = await ImagePipeline.applyToImage(pipeline, frame.image).whenComplete(frame.image.dispose);
    if (replaced != null) {
      codec.dispose();
      try {
        return await ImagePipeline.codecOf(replaced);
      } finally {
        replaced.dispose();
      }
    }
    if (reload == null || isCancelled) {
      return codec;
    }
    codec.dispose();
    final again = request = reload();
    return again.loadCodec();
  }

  Stream<ImageInfo> initialImageStream() async* {
    final cachedOperation = this.cachedOperation;
    if (isCancelled || cachedOperation == null) {
      return;
    }

    try {
      final cachedImage = await cachedOperation.valueOrCancellation();
      if (isCancelled || cachedImage == null) {
        return;
      }
      yield cachedImage;
    } catch (e, stack) {
      if (isCancelled) {
        return;
      }
      _log.severe('Error loading initial image', e, stack);
    } finally {
      this.cachedOperation = null;
    }
  }

  void cancel() {
    isCancelled = true;
    final hasActiveWork = !isFinished;

    final request = this.request;
    if (request != null) {
      this.request = null;
      request.cancel();
    }

    final operation = cachedOperation;
    if (operation != null) {
      cachedOperation = null;
      unawaited(operation.cancel());
    }

    if (hasActiveWork) {
      PaintingBinding.instance.imageCache.evict(key);
    }
  }
}

ImageProvider getFullImageProvider(
  BaseAsset asset, {
  Size size = const Size(1080, 1920),
  bool edited = true,
  String? localFilePath,
  Size? remoteThumbnailSize,
}) {
  // Create new provider and cache it
  final ImageProvider provider;
  if (localFilePath != null) {
    provider = _flutterDecodesFile(localFilePath)
        ? FileImage(File(localFilePath))
        : PlatformDecodedImageProvider.file(localFilePath);
  } else if (_shouldUseLocalAsset(asset)) {
    final id = asset is LocalAsset ? asset.id : (asset as RemoteAsset).localId!;
    provider = LocalFullImageProvider(
      id: id,
      size: size,
      assetType: asset.type,
      isAnimated: asset.isAnimatedImage,
      width: asset.width,
      height: asset.height,
      checksum: asset.checksum,
    );
  } else {
    final String assetId;
    final String thumbhash;
    if (asset is LocalAsset && asset.hasRemote) {
      assetId = asset.remoteId!;
      thumbhash = "";
    } else if (asset is RemoteAsset) {
      assetId = asset.id;
      thumbhash = asset.thumbHash ?? "";
    } else {
      throw ArgumentError("Unsupported asset type: ${asset.runtimeType}");
    }
    provider = RemoteFullImageProvider(
      assetId: assetId,
      thumbhash: thumbhash,
      assetType: asset.type,
      isAnimated: asset.isAnimatedImage,
      edited: edited,
      thumbnailSize: remoteThumbnailSize,
    );
  }

  return provider;
}

ImageProvider? getThumbnailImageProvider(
  BaseAsset asset, {
  Size size = kThumbnailResolution,

  /// Physical size to decode for remote thumbnails, or null for the source size.
  Size? remoteSize,
  bool edited = true,
}) {
  if (_shouldUseLocalAsset(asset)) {
    final id = asset is LocalAsset ? asset.id : (asset as RemoteAsset).localId!;
    return LocalThumbProvider(id: id, size: size, assetType: asset.type, checksum: asset.checksum);
  }

  final assetId = asset is RemoteAsset ? asset.id : (asset as LocalAsset).remoteId;
  final thumbhash = asset is RemoteAsset ? asset.thumbHash ?? "" : "";
  return assetId != null
      ? RemoteImageProvider.thumbnail(
          assetId: assetId,
          thumbhash: thumbhash,
          edited: edited,
          decodeSize: remoteSize,
          assetType: asset.type,
        )
      : null;
}

bool _flutterDecodesFile(String path) {
  try {
    final file = File(path).openSync();
    try {
      return PlatformImageDecoder.flutterDecodes(file.readSync(16));
    } finally {
      file.closeSync();
    }
  } on FileSystemException {
    return true;
  }
}

bool _shouldUseLocalAsset(BaseAsset asset) =>
    asset.hasLocal &&
    (!asset.hasRemote || !SettingsRepository.instance.appConfig.image.preferRemote) &&
    !asset.isEdited;
