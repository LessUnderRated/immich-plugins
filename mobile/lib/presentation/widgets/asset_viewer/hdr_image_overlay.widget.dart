import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:immich_mobile/infrastructure/plugins/plugin_api/viewer/image_pipeline.dart';
import 'package:immich_mobile/infrastructure/repositories/hdr_image.repository.dart';
import 'package:immich_mobile/presentation/widgets/images/local_image_provider.dart';
import 'package:immich_mobile/presentation/widgets/images/platform_decoded_image_provider.dart';

class HdrImageOverlay extends StatefulWidget {
  final String? localId;
  final String? filePath;
  final ImageSubject? subject;

  const HdrImageOverlay._({super.key, this.localId, this.filePath, this.subject});

  static HdrImageOverlay? forProvider(ImageProvider provider) => switch (provider) {
    LocalFullImageProvider(:final id, :final checksum, :final assetType, isAnimated: false) => HdrImageOverlay._(
      key: ValueKey('hdr:$id'),
      localId: id,
      subject: ImageSubject(localId: id, checksum: checksum, type: assetType),
    ),
    FileImage(:final file) => HdrImageOverlay._(key: ValueKey('hdr:${file.path}'), filePath: file.path),
    PlatformDecodedImageProvider(path: final String path) => HdrImageOverlay._(key: ValueKey('hdr:$path'), filePath: path),
    _ => null,
  };

  @override
  State<HdrImageOverlay> createState() => _HdrImageOverlayState();
}

class _HdrImageOverlayState extends State<HdrImageOverlay> {
  String? _handle;
  bool _prepared = false;
  Animation<double>? _routeAnimation;
  Animation<double>? _coveringAnimation;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    if (!await HdrImageRepository.isSupported() || !mounted) {
      return;
    }
    final handle = _handle = HdrImageRepository.newHandle();
    final prepared = await HdrImageRepository.prepare(handle, localId: widget.localId, filePath: widget.filePath);
    if (mounted && prepared) {
      setState(() => _prepared = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _listen(_routeAnimation, route?.animation, (animation) => _routeAnimation = animation);
    _listen(_coveringAnimation, route?.secondaryAnimation, (animation) => _coveringAnimation = animation);
  }

  void _listen(Animation<double>? current, Animation<double>? next, void Function(Animation<double>?) assign) {
    if (identical(current, next)) {
      return;
    }
    current?.removeStatusListener(_onRouteAnimationStatus);
    next?.addStatusListener(_onRouteAnimationStatus);
    assign(next);
  }

  void _onRouteAnimationStatus(AnimationStatus _) {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _coveringAnimation?.removeStatusListener(_onRouteAnimationStatus);
    final handle = _handle;
    if (handle != null) {
      unawaited(HdrImageRepository.release(handle));
    }
    super.dispose();
  }

  bool get _routeSettled =>
      (_routeAnimation?.isCompleted ?? true) && (_coveringAnimation?.isDismissed ?? true);

  bool get _processedByPipeline {
    final subject = widget.subject;
    return subject != null &&
        (ImagePipeline.isActiveFor(ImagePipelineTarget(ImageStage.preview, subject)) ||
            ImagePipeline.isActiveFor(ImagePipelineTarget(ImageStage.full, subject)));
  }

  @override
  Widget build(BuildContext context) {
    final handle = _handle;
    if (!_prepared || handle == null) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder(
      valueListenable: ImagePipeline.generation,
      builder: (context, _, _) {
        if (!_routeSettled || _processedByPipeline) {
          return const SizedBox.shrink();
        }
        return PlatformViewLink(
          viewType: HdrImageRepository.viewType,
          surfaceFactory: (context, controller) => AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          ),
          onCreatePlatformView: (params) {
            final controller = PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: HdrImageRepository.viewType,
              layoutDirection: TextDirection.ltr,
              creationParams: {'handle': handle},
              creationParamsCodec: const StandardMessageCodec(),
            );
            controller.addOnPlatformViewCreatedListener(params.onPlatformViewCreated);
            unawaited(controller.create());
            return controller;
          },
        );
      },
    );
  }
}
