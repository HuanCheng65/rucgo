import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/general/store.dart';

void main() {
  test('头一次读盘时几个请求同时来，读得慢的那个不会盖掉已经写进去的', () async {
    final tmp = Directory.systemTemp.createTempSync('stores');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final slowRead = Completer<void>();
    final disk = Completer<void>();
    var reads = 0;
    var writing = false;
    final stores = CallerStores(() async {
      if (writing) {
        await disk.future;
      } else if (++reads == 2) {
        await slowRead.future;
      }
      return tmp;
    });

    final first = stores.read('app');
    final second = stores.read('app');
    // 修好以后两次读是同一次，不会再有第二次来等。
    await first;
    writing = true;
    final write = stores.write('app', (m) => m['a'] = 1);
    await pumpEventQueue();
    // 写的那份还没落盘，慢的这次读到的是空的。
    slowRead.complete();
    await second;
    disk.complete();
    await write;
    expect(await stores.read('app'), {'a': 1});

    await stores.write('app', (m) => m['b'] = 2);
    expect(await CallerStores(() async => tmp).read('app'), {'a': 1, 'b': 2});
  });
}
