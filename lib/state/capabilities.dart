/// 能力层的目录，全 App 一份。迷你应用、以后的 Remi 适配都从这里调。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../capabilities/campus/places.dart';
import '../capabilities/device/clipboard.dart';
import '../capabilities/device/sms.dart';
import '../capabilities/general/notify.dart';
import '../capabilities/general/store.dart';
import '../capabilities/platform.dart';
import '../capabilities/registry.dart';
import 'places.dart';

final capabilityRegistryProvider = Provider<CapabilityRegistry>((ref) {
  final stores = CallerStores(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));
  return CapabilityRegistry([
    ...storeCapabilities(stores),
    ...notifyCapabilities(LocalCallerNotifier()),
    ...smsCapabilities(ChannelSmsInbox.forPlatform),
    ...clipboardCapabilities(),
    ...placeCapabilities(() => ref.read(campusPlacesProvider.future)),
  ]);
}, name: 'capabilityRegistry');
