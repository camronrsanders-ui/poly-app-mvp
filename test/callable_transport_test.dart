import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Transport invariant: every Cloud Functions callable in the app goes
/// through the shared `callFunction` transport in
/// lib/services/callable_http.dart — the one seam where the callable
/// transport lives, whose committed form delegates to the Firebase
/// Functions SDK.
///
/// A raw callable call anywhere else bypasses that seam. That is not a
/// style issue: the seam is what a build swaps when the SDK transport
/// cannot carry credentials (the founder's phone rig replaces this one
/// file with an authenticated emulator transport). PR #121's Shooting
/// Star service called the SDK directly, so on the phone its calls
/// arrived unauthenticated and Discover showed "Couldn't load star
/// options" while every routed feature worked.
void main() {
  test('no raw callable construction outside the shared transport', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) {
        continue;
      }
      if (entity.path == 'lib/services/callable_http.dart') {
        continue;
      }
      if (entity.readAsStringSync().contains('httpsCallable')) {
        offenders.add(entity.path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'Raw callable construction bypasses the shared callFunction '
          'transport: $offenders',
    );
  });

  test('the shared transport delegates to the SDK, nothing else', () {
    final helper = File('lib/services/callable_http.dart');
    expect(helper.existsSync(), isTrue);
    final source = helper.readAsStringSync();
    expect(source, contains('httpsCallable'));
    expect(source, isNot(contains('HttpClient')));
    expect(source, isNot(contains("import 'dart:io'")));
  });
}
