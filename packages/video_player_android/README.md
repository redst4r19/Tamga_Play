# video\_player\_android

The Android implementation of [`video_player`][1].

## Tamga Play local patch

This repository vendors the upstream 2.13.0 package source under its BSD license
and adds a private MethodChannel/EventChannel bridge for subtitle tracks and
text cues on the existing ExoPlayer instance. The bridge does not create another
player. Upstream package APIs remain unchanged.

## Usage

This package is [endorsed][2], which means you can simply use `video_player`
normally. This package will be automatically included in your app when you do,
so you do not need to add it to your `pubspec.yaml`.

However, if you `import` this package to use any of its APIs directly, you
should add it to your `pubspec.yaml` as usual.

## Known issues

Using `VideoViewType.platformView` is not currently recommended on Android due to a known [issue][3] affecting platform views on Android.

[1]: https://pub.dev/packages/video_player
[2]: https://flutter.dev/to/endorsed-federated-plugin
[3]: https://github.com/flutter/flutter/issues/164899
