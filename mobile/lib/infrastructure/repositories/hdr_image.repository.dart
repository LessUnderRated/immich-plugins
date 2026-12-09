import 'dart:io';

import 'package:flutter/services.dart';

class HdrImageRepository {
  static const viewType = 'immich/hdr_image';
  static const _channel = MethodChannel('immich/hdr_images');

  static Future<bool>? _isSupported;
  static int _nextHandle = 0;

  const HdrImageRepository._();

  static Future<bool> isSupported() => _isSupported ??= Platform.isAndroid
      ? _channel.invokeMethod<bool>('isSupported').then((value) => value ?? false, onError: (_) => false)
      : Future.value(false);

  static String newHandle() => 'hdr-${_nextHandle++}';

  static Future<bool> prepare(String handle, {String? localId, String? filePath}) => _channel
      .invokeMethod<bool>('prepare', {'handle': handle, 'id': localId, 'path': filePath})
      .then((value) => value ?? false, onError: (_) => false);

  static Future<void> release(String handle) =>
      _channel.invokeMethod<void>('release', {'handle': handle}).catchError((_) {});
}
