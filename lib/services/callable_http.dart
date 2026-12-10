import 'package:cloud_functions/cloud_functions.dart';

/// The app's single Cloud Functions callable transport.
///
/// Every service routes its callable invocations through [callFunction]
/// so the callable transport lives in exactly one seam (pinned by
/// test/callable_transport_test.dart). This committed implementation
/// delegates to the Firebase Functions SDK and returns the callable's
/// result data; SDK failures propagate unchanged as
/// [FirebaseFunctionsException]s, so callers keep the exact error
/// mapping they had when they called the SDK directly.
///
/// A build that cannot use the SDK transport (the local device rig,
/// whose SDK calls reach the emulator without credentials) replaces
/// this one file with an implementation honoring the same contract —
/// same signature, same result data, same exception type on failure.
Future<dynamic> callFunction(
  String name, [
  Map<String, dynamic>? data,
]) async {
  final result =
      await FirebaseFunctions.instance.httpsCallable(name).call(data);
  return result.data;
}
