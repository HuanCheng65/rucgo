/// media.pick 在界面这一侧：应用正开着、用户正看着时才弹相册或相机。
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

import '../agent/campus/images.dart' show imageEdge;
import '../capabilities/capability.dart';
import '../capabilities/general/media.dart';
import 'apps.dart';
import 'pages.dart';

class MiniAppMediaPicker implements MediaPicker {
  const MiniAppMediaPicker();

  @override
  Future<List<Uint8List>> pick(String caller, {required bool camera, required int limit}) async {
    final app = miniAppByCaller(caller);
    final route = app == null ? null : openMiniAppRoute(app.id);
    if (route == null || !MiniPages.showing(route)) {
      throw const CapabilityError(CapabilityError.denied, '只能在用户正看着这个应用时选图');
    }
    final picker = ImagePicker();
    final double edge = imageEdge.toDouble();
    final files = camera
        ? [?await picker.pickImage(source: ImageSource.camera, maxWidth: edge, maxHeight: edge, imageQuality: 85)]
        : limit == 1
            ? [?await picker.pickImage(source: ImageSource.gallery, maxWidth: edge, maxHeight: edge, imageQuality: 85)]
            : await picker.pickMultiImage(maxWidth: edge, maxHeight: edge, imageQuality: 85, limit: limit);
    return [for (final f in files) await _jpeg(await f.readAsBytes())];
  }

  /// PNG、HEIC 转出来的图等不是 JPEG 的，转成 JPEG（存的、交给模型的都按 JPEG）。
  static Future<Uint8List> _jpeg(Uint8List bytes) async {
    if (bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8) return bytes;
    return Isolate.run(() {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) throw const CapabilityError(CapabilityError.failed, '这张图读不出来');
      return img.encodeJpg(decoded, quality: 85);
    });
  }
}
