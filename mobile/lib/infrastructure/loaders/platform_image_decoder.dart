import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

class PlatformImageDecoder {
  static const _channel = MethodChannel('immich/image_decoder');

  const PlatformImageDecoder._();

  static bool flutterDecodes(Uint8List bytes) {
    bool startsWith(List<int> signature, [int offset = 0]) {
      if (bytes.length < offset + signature.length) {
        return false;
      }
      for (var i = 0; i < signature.length; i++) {
        if (bytes[offset + i] != signature[i]) {
          return false;
        }
      }
      return true;
    }

    return startsWith(const [0xFF, 0xD8, 0xFF]) ||
        startsWith(const [0x89, 0x50, 0x4E, 0x47]) ||
        startsWith('GIF8'.codeUnits) ||
        startsWith('BM'.codeUnits) ||
        (startsWith('RIFF'.codeUnits) && startsWith('WEBP'.codeUnits, 8));
  }

  static Future<ui.Image?> decode(Uint8List bytes) async {
    if (!Platform.isAndroid) {
      return null;
    }
    final Map<String, int>? result;
    try {
      result = await _channel.invokeMapMethod<String, int>('decode', {'bytes': bytes});
    } on PlatformException {
      return null;
    }
    if (result == null) {
      return null;
    }
    final pointer = Pointer<Uint8>.fromAddress(result['pointer']!);
    final width = result['width']!;
    final height = result['height']!;
    final rowBytes = result['rowBytes']!;

    final ui.ImmutableBuffer buffer;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(pointer.asTypedList(rowBytes * height));
    } finally {
      malloc.free(pointer);
    }
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      rowBytes: rowBytes,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    buffer.dispose();
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  }
}
