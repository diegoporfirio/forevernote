import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs before every test in `test/`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Tests intentionally open several in-memory databases in the same process.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  TestWidgetsFlutterBinding.ensureInitialized();
  await testMain();
}
