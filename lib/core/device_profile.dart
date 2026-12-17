import 'dart:io';

import 'package:flutter/services.dart';

const _deviceChannel = MethodChannel('tamga/device');

Future<bool> isAndroidTvDevice() async {
  if (!Platform.isAndroid) return false;
  return await _deviceChannel.invokeMethod<bool>('isAndroidTv') ?? false;
}
