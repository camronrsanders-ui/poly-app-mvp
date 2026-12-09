import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../config/firebase_runtime.dart';
import 'callable_http.dart';

const int _maxSupportedEpochMillis = 253402300799999;

DateTime? _trustedDateFromMillis(Object? value) {
  if (value is! int || value < 0 || value > _maxSupportedEpochMillis) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch(value);
}

class ProfileMediaUpload {
  const ProfileMediaUpload({
    required this.photoId,
    required this.requiredContentType,
    required this.uploadTransport,
    this.uploadUrl,
  });

  final String photoId;
  final Uri? uploadUrl;
  final String requiredContentType;
  final String uploadTransport;
}

class ProfileMediaStatus {
  const ProfileMediaStatus({
    required this.photoId,
    required this.status,
    required this.contentType,
    this.rejectionReasonCode,
    this.createdAt,
    this.processedAt,
    this.reviewedAt,
  });

  final String photoId;
  final String status;
  final String contentType;

  /// Display-safe rejection reason code from the server taxonomy
  /// (for example 'community_guidelines' or 'image_processing');
  /// null unless the photo is rejected. The raw stored reason never
  /// crosses the API, so this code is all the UI may render.
  final String? rejectionReasonCode;
  final DateTime? createdAt;
  final DateTime? processedAt;
  final DateTime? reviewedAt;

  factory ProfileMediaStatus.fromMap(Map<String, dynamic> data) {
    final photoId = data['photoId'] as String?;
    if (photoId == null || photoId.isEmpty) {
      throw StateError('Profile photo status was missing its photoId.');
    }
    return ProfileMediaStatus(
      photoId: photoId,
      status: data['status'] as String? ?? 'unknown',
      contentType: data['contentType'] as String? ?? '',
      rejectionReasonCode: data['rejectionReasonCode'] as String?,
      createdAt: _trustedDateFromMillis(data['createdAtMs']),
      processedAt: _trustedDateFromMillis(data['processedAtMs']),
      reviewedAt: _trustedDateFromMillis(data['reviewedAtMs']),
    );
  }
}

class VisibleProfilePhoto {
  const VisibleProfilePhoto({
    required this.photoId,
    required this.url,
    this.createdAt,
  });

  final String photoId;
  final Uri url;
  final DateTime? createdAt;

  factory VisibleProfilePhoto.fromMap(Map<String, dynamic> data) {
    final photoId = data['photoId'] as String?;
    final rawUrl = data['url'] as String?;
    if (photoId == null ||
        photoId.isEmpty ||
        rawUrl == null ||
        rawUrl.isEmpty) {
      throw StateError('Visible profile photo response was incomplete.');
    }
    return VisibleProfilePhoto(
      photoId: photoId,
      url: Uri.parse(rawUrl),
      createdAt: _trustedDateFromMillis(data['createdAtMs']),
    );
  }
}

class ProfileMediaService {

  Future<ProfileMediaUpload> beginUpload(String contentType) async {
    final data = await callFunction('beginProfilePhotoUpload', {
      'contentType': contentType,
    });
    final photoId = data['photoId'] as String?;
    final rawUploadUrl = data['uploadUrl'] as String?;
    final requiredContentType = data['requiredContentType'] as String?;
    final uploadTransport = data['uploadTransport'] as String? ?? 'signed_url';
    if (photoId == null || requiredContentType == null) {
      throw StateError('Profile photo upload authorization was incomplete.');
    }
    if (uploadTransport != 'signed_url' &&
        uploadTransport != 'emulator_confirm_callable') {
      throw StateError('Profile photo upload transport was invalid.');
    }
    if (uploadTransport == 'signed_url' &&
        (rawUploadUrl == null || rawUploadUrl.isEmpty)) {
      throw StateError('Profile photo upload URL was missing.');
    }
    if (uploadTransport == 'emulator_confirm_callable' &&
        !useFirebaseEmulators) {
      throw StateError(
          'Emulator profile photo transport is disabled in this build.');
    }
    return ProfileMediaUpload(
      photoId: photoId,
      uploadUrl: rawUploadUrl == null ? null : Uri.parse(rawUploadUrl),
      requiredContentType: requiredContentType,
      uploadTransport: uploadTransport,
    );
  }

  Future<void> uploadBytes({
    required ProfileMediaUpload authorization,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty) throw ArgumentError('Photo is empty.');
    if (bytes.length > 10 * 1024 * 1024) {
      throw ArgumentError('Photo must be 10 MB or smaller.');
    }

    if (authorization.uploadTransport == 'emulator_confirm_callable') {
      if (!useFirebaseEmulators) {
        throw StateError(
            'Local profile photo upload is disabled in this build.');
      }
      await callFunction('confirmProfilePhotoUpload', {
        'photoId': authorization.photoId,
        'contentType': authorization.requiredContentType,
        'emulatorBytesBase64': base64Encode(bytes),
      });
      return;
    }

    final uploadUrl = authorization.uploadUrl;
    if (uploadUrl == null) {
      throw StateError('Profile photo upload URL was missing.');
    }
    final client = HttpClient();
    try {
      final request = await client.putUrl(uploadUrl);
      request.headers.contentType =
          ContentType.parse(authorization.requiredContentType);
      request.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
            'Profile photo upload failed (${response.statusCode}).');
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<String> confirmUpload(String photoId) async {
    final data =
        await callFunction('confirmProfilePhotoUpload', {'photoId': photoId});
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    return resultData['status'] as String? ?? 'pending_processing';
  }

  Future<List<ProfileMediaStatus>> listMyPhotos() async {
    final data = await callFunction('listMyProfilePhotos');
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final raw = resultData['photos'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) =>
            ProfileMediaStatus.fromMap(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  Future<List<VisibleProfilePhoto>> listVisiblePhotos(String ownerUid) async {
    final payload = <String, dynamic>{'ownerUid': ownerUid};
    if (useFirebaseEmulators) {
      payload['emulatorHost'] = firebaseEmulatorHost;
    }
    final data = await callFunction('listMyProfilePhotos', payload);
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final raw = resultData['photos'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) =>
            VisibleProfilePhoto.fromMap(Map<String, dynamic>.from(item)))
        .toList(growable: false);
  }

  Future<Uri> getAccessUrl(String photoId) async {
    final payload = <String, dynamic>{'photoId': photoId};
    if (useFirebaseEmulators) {
      payload['emulatorHost'] = firebaseEmulatorHost;
    }
    final data = await callFunction('getProfilePhotoAccess', payload);
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final url = resultData['url'] as String?;
    if (url == null || url.isEmpty) {
      throw StateError('Profile photo access response was incomplete.');
    }
    return Uri.parse(url);
  }

  Future<void> deletePhoto(String photoId) async {
    final data =
        await callFunction('deleteProfilePhoto', {'photoId': photoId});
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    if (resultData['deleted'] != true) {
      throw StateError('Profile photo was not deleted.');
    }
  }
}
