import 'dart:io';

import 'package:flutter/services.dart';

const _deviceChannel = MethodChannel('tamga/device');

Future<bool> isAndroidTvDevice() async {
  if (!Platform.isAndroid) return false;
  return await _deviceChannel.invokeMethod<bool>('isAndroidTv') ?? false;
}

/// Android Window `FLAG_KEEP_SCREEN_ON` + `decorView.keepScreenOn` bayrağını
/// doğrudan native pencere üzerinde açıp kapatır (Mi Box 3. nesil ve Android TV'de
/// yayın izlenirken sistem ekran koruyucusunun devreye girmesini engeller).
Future<void> setNativeKeepScreenOn(bool enabled) async {
  if (!Platform.isAndroid) return;
  try {
    await _deviceChannel.invokeMethod<void>('setKeepScreenOn', {'enabled': enabled});
  } catch (_) {}
}
