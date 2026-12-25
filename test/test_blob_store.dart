import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:pillar_ai/services/local_blob_store.dart';

/// Opens photo storage in a temporary folder of its own.
///
/// Test files run at the same time, and Hive locks its files. Two test files
/// opening the app's shared fallback folder can fail with "lock failed".
Future<void> initTestBlobStore() async {
  final dir = Directory.systemTemp.createTempSync('first_sign_test_');
  addTearDown(() async {
    await Hive.close(); // Windows can't delete files that are still open.
    dir.deleteSync(recursive: true);
  });
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (_) async => dir.path);
  try {
    await LocalBlobStore.instance.init();
  } finally {
    // Only the storage folder is faked; fonts look here too.
    messenger.setMockMethodCallHandler(channel, null);
  }
}
