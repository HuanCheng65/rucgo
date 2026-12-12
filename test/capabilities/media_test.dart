// media.pick：图存进应用自己的文件夹，应用只拿编号；后台不能选；删应用时一起删。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/media.dart';
import 'package:rucgo/capabilities/registry.dart';

class _Caller implements CapabilityCaller {
  @override
  String get id => 'app:notes';
  @override
  String get name => 'notes';
  @override
  Set<String> get scopes => const {'media'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => true;
}

class _Picker implements MediaPicker {
  _Picker(this.images);

  final List<Uint8List> images;
  (bool, int)? asked;

  @override
  Future<List<Uint8List>> pick(String caller, {required bool camera, required int limit}) async {
    asked = (camera, limit);
    return images;
  }
}

void main() {
  test('选图、读、删；后台报 not_available', () async {
    final dir = Directory.systemTemp.createTempSync('media_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = MediaStore(() async => dir);
    final jpeg = img.encodeJpg(img.Image(width: 30, height: 20));
    MediaPicker? picker = _Picker([jpeg, jpeg]);
    final registry = CapabilityRegistry(mediaCapabilities(store, () => picker));

    final picked = await registry.call('media.pick', {'limit': 1}, _Caller()) as List;
    expect((picker as _Picker).asked, (false, 1));
    expect(picked, hasLength(1), reason: '多交的不要');
    final first = picked.single as Map;
    expect((first['width'], first['height']), (30, 20));
    final id = first['id']! as String;
    expect(await store.file('app:notes', id), isNotNull);
    expect(store.fileNow('app:notes', id), isNotNull);
    expect(await store.file('app:other', id), isNull, reason: '别的应用拿编号也读不到');
    expect(await store.file('app:notes', '../store.json'), isNull);
    expect(await store.dataUri('app:notes', id), startsWith('data:image/jpeg;base64,'));

    expect(await registry.call('media.delete', {'id': id}, _Caller()), isTrue);
    expect(await store.file('app:notes', id), isNull);

    await registry.call('media.pick', {}, _Caller());
    await store.clear('app:notes');
    expect(Directory('${dir.path}/app_notes/media').existsSync(), isFalse);

    picker = null;
    Object? error;
    try {
      await registry.call('media.pick', {}, _Caller());
    } on CapabilityError catch (e) {
      error = e.code;
    }
    expect(error, CapabilityError.notAvailable);
  });
}
