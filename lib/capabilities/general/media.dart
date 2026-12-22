/// media.pick：让用户选图或拍照，交给应用一个编号。
///
/// 图片的字节不进 JS：应用拿到的只是编号和宽高，显示用 `<Image src="media:编号" />`，
/// 交给模型用 ai 的 image(编号)。图存在这个应用自己的文件夹里，删应用时一起删。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../capability.dart';

/// App 界面那一侧：怎么选。界面没起来（后台）时没有。
abstract interface class MediaPicker {
  /// 应用 [caller] 要用户选最多 [limit] 张图（[camera] 为真时拍一张）。交回 JPEG，
  /// 长边已缩到 1568 以内。用户取消为空。[caller] 不在最前面时抛 [CapabilityError]（denied）。
  Future<List<Uint8List>> pick(String caller, {required bool camera, required int limit});
}

/// 各应用的图：`<root>/<调用方>/media/<编号>.jpg`。
class MediaStore {
  MediaStore(this._root);

  final Future<Directory> Function() _root;
  String? _rootPath;

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
  static final _id = RegExp(r'^[a-f0-9]{16}$');

  Future<Directory> _dir(String caller) async {
    final root = await _root();
    _rootPath = root.path;
    return Directory('${root.path}/${_safe(caller)}/media');
  }

  /// 编号对的图；编号不像样、图不在为空。
  Future<File?> file(String caller, String id) async {
    if (!_id.hasMatch(id)) return null;
    final f = File('${(await _dir(caller)).path}/$id.jpg');
    return f.existsSync() ? f : null;
  }

  /// 不用等的版本：用过一次以后才知道目录在哪，之前为空。界面画图时先试这个。
  File? fileNow(String caller, String id) {
    final root = _rootPath;
    if (root == null || !_id.hasMatch(id)) return null;
    final f = File('$root/${_safe(caller)}/media/$id.jpg');
    return f.existsSync() ? f : null;
  }

  Future<Map<String, Object?>> save(String caller, Uint8List jpeg) async {
    final info = img.findDecoderForData(jpeg)?.startDecode(jpeg);
    if (info == null) throw const CapabilityError(CapabilityError.failed, '这张图读不出来');
    final dir = await _dir(caller);
    await dir.create(recursive: true);
    final random = Random.secure();
    final id = [for (var i = 0; i < 8; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
    await File('${dir.path}/$id.jpg').writeAsBytes(jpeg, flush: true);
    return {'id': id, 'width': info.width, 'height': info.height};
  }

  Future<bool> delete(String caller, String id) async {
    final f = await file(caller, id);
    if (f == null) return false;
    await f.delete();
    return true;
  }

  /// 删应用时调。
  Future<void> clear(String caller) async {
    final dir = await _dir(caller);
    if (await dir.exists()) await dir.delete(recursive: true);
  }

  /// 交给模型的 data URI。
  Future<String?> dataUri(String caller, String id) async {
    final f = await file(caller, id);
    if (f == null) return null;
    return 'data:image/jpeg;base64,${base64Encode(await f.readAsBytes())}';
  }
}

List<Capability> mediaCapabilities(MediaStore store, MediaPicker? Function() picker) => [
      Capability(
        name: 'media.pick',
        version: 1,
        consequence: Consequence.read,
        scope: 'media',
        description: '让用户从相册选图（{limit} 最多几张，默认 1，最多 9）或拍一张（{camera: true}），'
            '只能在用户正看着这个应用时调（如点了按钮）。返回 [{id, width, height}]，用户取消为空列表。'
            '显示用 <Image src={"media:" + id} />，交给模型用 image(id)。',
        run: (caller, a) async {
          final p = picker();
          if (p == null) throw const CapabilityError(CapabilityError.notAvailable, '后台不能选图，要在应用界面里调');
          final limit = switch (a['limit']) {
            null => 1,
            final num n when n >= 1 && n <= 9 => n.toInt(),
            _ => throw const CapabilityError(CapabilityError.invalid, 'limit 要是 1 到 9'),
          };
          final picked = await p.pick(caller.id, camera: a['camera'] == true, limit: limit);
          return [for (final bytes in picked.take(limit)) await store.save(caller.id, bytes)];
        },
      ),
      Capability(
        name: 'media.delete',
        version: 1,
        consequence: Consequence.local,
        scope: 'media',
        description: '删掉选过的一张图 {id}。不用了的图记得删。',
        run: (caller, a) async => store.delete(caller.id, a.need<String>('id')),
      ),
    ];
