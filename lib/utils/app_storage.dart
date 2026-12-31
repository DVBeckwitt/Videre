import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

bool get usesLinuxStorage =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

/// Linux Documents is a user folder and may be unset. Keep existing mobile
/// profiles and private files at their original locations.
Future<Directory> appStorageDirectory() => usesLinuxStorage
    ? getApplicationSupportDirectory()
    : getApplicationDocumentsDirectory();
