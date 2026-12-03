import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../config/firebase_runtime.dart';

enum DiscoverLocationStatus {
  ready,
  denied,
  restricted,
  servicesDisabled,
  unavailable,
}

class DiscoverLocationSample {
  const DiscoverLocationSample({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.observedAt,
  });

  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final DateTime observedAt;
}

class DiscoverLocationOutcome {
  const DiscoverLocationOutcome(this.status, {this.sample});

  final DiscoverLocationStatus status;
  final DiscoverLocationSample? sample;

  static DiscoverLocationOutcome fromPlatformValue(Object? value) {
    if (value is! Map) {
      return const DiscoverLocationOutcome(
        DiscoverLocationStatus.unavailable,
      );
    }
    final status = value['status']?.toString();
    if (status != 'ready') {
      return DiscoverLocationOutcome(
        switch (status) {
          'denied' => DiscoverLocationStatus.denied,
          'restricted' => DiscoverLocationStatus.restricted,
          'services_disabled' => DiscoverLocationStatus.servicesDisabled,
          _ => DiscoverLocationStatus.unavailable,
        },
      );
    }

    final latitude = (value['latitude'] as num?)?.toDouble();
    final longitude = (value['longitude'] as num?)?.toDouble();
    final accuracy = (value['accuracyMeters'] as num?)?.toDouble();
    final observedAtMs = (value['observedAtMs'] as num?)?.toInt();
    if (latitude == null ||
        longitude == null ||
        accuracy == null ||
        observedAtMs == null ||
        !latitude.isFinite ||
        !longitude.isFinite ||
        !accuracy.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180 ||
        accuracy < 0) {
      return const DiscoverLocationOutcome(
        DiscoverLocationStatus.unavailable,
      );
    }

    return DiscoverLocationOutcome(
      DiscoverLocationStatus.ready,
      sample: DiscoverLocationSample(
        latitude: latitude,
        longitude: longitude,
        accuracyMeters: accuracy,
        observedAt: DateTime.fromMillisecondsSinceEpoch(observedAtMs),
      ),
    );
  }
}

abstract interface class DiscoverLocationProvider {
  Future<DiscoverLocationOutcome> requestCurrentLocation();

  Future<void> openSettings(DiscoverLocationStatus status);
}

class PlatformDiscoverLocationProvider implements DiscoverLocationProvider {
  const PlatformDiscoverLocationProvider();

  static const _channel = MethodChannel('com.polycircle.app/discover_location');
  static const _timeout = Duration(seconds: 18);
  static const _acceptanceLocationEnabled = bool.fromEnvironment(
    'POLYCIRCLE_ACCEPTANCE_LOCATION',
    defaultValue: false,
  );

  @override
  Future<DiscoverLocationOutcome> requestCurrentLocation() async {
    if (kDebugMode && useFirebaseEmulators && _acceptanceLocationEnabled) {
      return DiscoverLocationOutcome(
        DiscoverLocationStatus.ready,
        sample: DiscoverLocationSample(
          latitude: 12.3456,
          longitude: -45.6789,
          accuracyMeters: 5,
          observedAt: DateTime.now(),
        ),
      );
    }
    try {
      final value = await _channel
          .invokeMethod<Object?>('requestCurrentLocation')
          .timeout(_timeout);
      return DiscoverLocationOutcome.fromPlatformValue(value);
    } on TimeoutException {
      return const DiscoverLocationOutcome(
        DiscoverLocationStatus.unavailable,
      );
    } on PlatformException {
      return const DiscoverLocationOutcome(
        DiscoverLocationStatus.unavailable,
      );
    } on MissingPluginException {
      return const DiscoverLocationOutcome(
        DiscoverLocationStatus.unavailable,
      );
    }
  }

  @override
  Future<void> openSettings(DiscoverLocationStatus status) async {
    try {
      await _channel.invokeMethod<void>('openLocationSettings', {
        'target': status == DiscoverLocationStatus.servicesDisabled
            ? 'location_services'
            : 'app_permission',
      });
    } on PlatformException {
      // Settings guidance is best-effort. The visible Retry action remains.
    } on MissingPluginException {
      // Non-mobile test/preview platforms retain the visible Retry action.
    }
  }
}

/// Session-scoped record of the last successful Discover location write.
///
/// The `updateDiscoverLocation` callable is rate-limited server-side
/// (12 writes per hour), and the app shell remounts Discover on every
/// entry, disposing the screen's State. Holding the last successful write
/// in this session object — shared by default, in memory only — lets a
/// remounted Discover reuse a still-fresh stored location instead of
/// rewriting it on every entry. Only successful writes are recorded: a
/// failed write leaves the session untouched, so the next mount retries
/// the write instead of treating the location as current.
class DiscoverLocationSession {
  DiscoverLocationSession();

  /// The session shared by every production Discover screen. Tests inject
  /// their own instance for isolation.
  static final DiscoverLocationSession shared = DiscoverLocationSession();

  DateTime? _lastSuccessfulLocationWriteAt;

  /// When the last successful location write completed during this app
  /// session, or null when no write has succeeded yet.
  DateTime? get lastSuccessfulLocationWriteAt =>
      _lastSuccessfulLocationWriteAt;

  /// Whether a successful write exists that is younger than [interval].
  bool hasFreshLocationWrite(DateTime now, Duration interval) {
    final writtenAt = _lastSuccessfulLocationWriteAt;
    return writtenAt != null && now.difference(writtenAt) < interval;
  }

  /// Records a successful location write at [writtenAt]. Callers must
  /// only record writes the server accepted.
  void recordSuccessfulLocationWrite(DateTime writtenAt) {
    _lastSuccessfulLocationWriteAt = writtenAt;
  }
}
