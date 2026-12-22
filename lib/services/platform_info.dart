// which platform this build is running on, beyond kIsWeb's web / not-web

import 'package:flutter/foundation.dart';

/// the native iPhone/iPad app: records the screen with ReplayKit (ScreenRecorder.swift), and its
/// updates come from sideloading, not the APK updater
bool get isNativeIOS => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
