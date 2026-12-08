import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../services/profile_media_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/sky_app_bar.dart';

typedef ProfilePhotosLoader = Future<List<ProfileMediaStatus>> Function();
typedef ProfilePhotoAccessLoader = Future<Uri> Function(String photoId);
typedef ProfilePhotoDeleteAction = Future<void> Function(String photoId);

/// Member-facing copy for a failed photo upload (M-7). Only an
/// 'invalid-argument' failure is actually about the image itself —
/// the confirm callable's validation rejection. The daily cap cannot
/// be helped by trying another image, and a verification failure is
/// not an image problem; neither may be reported as one.
@visibleForTesting
String profilePhotoUploadErrorMessage(String? code) {
  switch (code) {
    case 'resource-exhausted':
      return "You've reached the daily photo limit — you can add more tomorrow.";
    case 'unauthenticated':
      return "We couldn't verify the app — check your connection and try again.";
    case 'invalid-argument':
      return 'Could not upload that photo. Please try another image.';
    default:
      return 'Could not upload that photo. Please try again.';
  }
}

class ProfilePhotosScreen extends StatefulWidget {
  const ProfilePhotosScreen({super.key})
      : loadPhotos = null,
        getAccessUrl = null,
        deletePhoto = null;

  @visibleForTesting
  const ProfilePhotosScreen.test({
    super.key,
    required this.loadPhotos,
    required this.getAccessUrl,
    required this.deletePhoto,
  });

  final ProfilePhotosLoader? loadPhotos;
  final ProfilePhotoAccessLoader? getAccessUrl;
  final ProfilePhotoDeleteAction? deletePhoto;

  @override
  State<ProfilePhotosScreen> createState() => _ProfilePhotosScreenState();
}

class _ProfilePhotosScreenState extends State<ProfilePhotosScreen> {
  ProfileMediaService? _serviceInstance;

  ProfileMediaService get _service =>
      _serviceInstance ??= ProfileMediaService();

  final _picker = ImagePicker();
  final Set<String> _deletingPhotoIds = <String>{};

  bool _loading = true;
  bool _uploading = false;
  bool _loadFailed = false;
  List<ProfileMediaStatus> _photos = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<List<ProfileMediaStatus>> _loadPhotos() {
    final loadPhotos = widget.loadPhotos;
    if (loadPhotos != null) return loadPhotos();
    return _service.listMyPhotos();
  }

  Future<Uri> _getAccessUrl(String photoId) {
    final getAccessUrl = widget.getAccessUrl;
    if (getAccessUrl != null) return getAccessUrl(photoId);
    return _service.getAccessUrl(photoId);
  }

  Future<void> _deletePhotoById(String photoId) {
    final deletePhoto = widget.deletePhoto;
    if (deletePhoto != null) return deletePhoto(photoId);
    return _service.deletePhoto(photoId);
  }

  Future<void> _reload() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadFailed = false;
      });
    }
    try {
      final photos = await _loadPhotos();
      if (mounted) setState(() => _photos = photos);
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String? _contentTypeFor(XFile file) {
    final mime = file.mimeType?.trim().toLowerCase();
    if (mime == 'image/jpeg' || mime == 'image/png' || mime == 'image/webp') {
      return mime;
    }

    final lower = file.name.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    return null;
  }

  Future<void> _pickAndUpload() async {
    if (_uploading) return;
    final picked = await _picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 4096,
      maxHeight: 4096,
      imageQuality: 92,
    );
    if (picked == null || !mounted) return;

    final contentType = _contentTypeFor(picked);
    if (contentType == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a JPEG, PNG, or WebP image.')),
      );
      return;
    }

    setState(() => _uploading = true);
    try {
      final Uint8List bytes = await picked.readAsBytes();
      if (bytes.isEmpty || bytes.length > 10 * 1024 * 1024) {
        throw ArgumentError('Photo must be 10 MB or smaller.');
      }

      final authorization = await _service.beginUpload(contentType);
      await _service.uploadBytes(authorization: authorization, bytes: bytes);
      await _service.confirmUpload(authorization.photoId);
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                'Photo uploaded securely. It will appear after processing and safety review.'),
          ),
        );
      }
    } on FirebaseFunctionsException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(profilePhotoUploadErrorMessage(error.code))),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not upload that photo. Please try again.')),
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'awaiting_upload':
        return 'Waiting for upload';
      case 'pending_processing':
        return 'Processing securely';
      case 'processed_pending_review':
        return 'Awaiting safety review';
      case 'active':
        return 'Visible on your profile';
      case 'rejected':
        return 'Not approved';
      case 'removed':
        return 'Removed';
      default:
        return 'Status unavailable';
    }
  }

  /// Plain-language guidance for a rejected photo, mapped from the
  /// server-owned reason code (H-9). Machine codes read as file
  /// problems; review codes name the category. No appeal flow exists
  /// anywhere in the product, so the copy must not promise one.
  String _rejectionGuidance(String? reasonCode) {
    switch (reasonCode) {
      case 'content_type_mismatch':
        return "That file's contents didn't match its image type — try exporting it as a JPEG or PNG and upload again.";
      case 'upload_validation':
      case 'invalid_processing_state':
      case 'storage_validation':
      case 'image_processing':
        return "That file couldn't be processed — try exporting it as a JPEG or PNG and upload again.";
      case 'image_quality':
        return 'That photo was too dark or blurry to approve — try a clearer one.';
      default:
        // community_guidelines, other_policy, moderation_policy, and
        // any unrecognized code: the honest generic policy guidance.
        return "That photo doesn't meet the community guidelines. You can read the guidelines under Get help & learn.";
    }
  }

  IconData _statusIcon(String status) {
    switch (status) {
      case 'active':
        return Icons.check_circle_outline;
      case 'rejected':
      case 'removed':
        return Icons.remove_circle_outline;
      case 'processed_pending_review':
        return Icons.verified_user_outlined;
      default:
        return Icons.hourglass_top;
    }
  }

  Future<void> _viewPhoto(ProfileMediaStatus photo) async {
    if (photo.status != 'active') return;
    await showDialog<void>(
      context: context,
      builder: (context) => AppTheme.darkModal(_ProtectedPhotoViewer(
        requestAccess: () => _getAccessUrl(photo.photoId),
      )),
    );
  }

  Future<void> _deletePhoto(ProfileMediaStatus photo) async {
    if (_deletingPhotoIds.contains(photo.photoId)) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AppTheme.darkModal(AlertDialog(
        title: const Text('Delete this photo?'),
        content: const Text(
            'This removes the photo from Polycircle. This action cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete')),
        ],
      )),
    );
    if (confirmed != true ||
        !mounted ||
        _deletingPhotoIds.contains(photo.photoId)) {
      return;
    }

    setState(() => _deletingPhotoIds.add(photo.photoId));
    try {
      await _deletePhotoById(photo.photoId);
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile photo deleted.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not delete this photo right now.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _deletingPhotoIds.remove(photo.photoId));
      } else {
        _deletingPhotoIds.remove(photo.photoId);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: SkyAppBar(title: const Text('Profile photos')),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          children: [
            Text('Protected profile photos',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text(
              'Uploads go to a private quarantine area first. Polycircle validates and re-encodes them before review, and approved photos are delivered through short-lived protected links rather than permanent public URLs.',
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _uploading ? null : _pickAndUpload,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label:
                  Text(_uploading ? 'Uploading securely…' : 'Choose a photo'),
            ),
            const SizedBox(height: 8),
            const Text('JPEG, PNG, or WebP • 10 MB maximum'),
            const SizedBox(height: 22),
            if (_loading)
              const Center(
                  child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ))
            else if (_loadFailed)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    children: [
                      const Text(
                        'Could not load profile photos right now.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 6),
                      TextButton(
                        onPressed: () {
                          if (!_loading) _reload();
                        },
                        child: const Text('Retry photos'),
                      ),
                    ],
                  ),
                ),
              )
            else if (_photos.isEmpty)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(22),
                  child: Column(
                    children: [
                      Icon(Icons.photo_library_outlined, size: 48),
                      SizedBox(height: 10),
                      Text('No profile photos yet'),
                      SizedBox(height: 6),
                      Text(
                          'Add a photo when you are ready. Nothing is made visible until processing and review are complete.',
                          textAlign: TextAlign.center),
                    ],
                  ),
                ),
              )
            else
              ..._photos.map((photo) => Card(
                    child: ListTile(
                      leading: Icon(_statusIcon(photo.status)),
                      title: Text(_statusLabel(photo.status)),
                      subtitle: Text(
                        photo.status == 'active'
                            ? 'Approved and available through protected delivery.'
                            : photo.status == 'rejected'
                                ? _rejectionGuidance(photo.rejectionReasonCode)
                                : 'Photo ID ${photo.photoId.substring(0, photo.photoId.length.clamp(0, 8))}',
                      ),
                      onTap: photo.status == 'active'
                          ? () => _viewPhoto(photo)
                          : null,
                      trailing: PopupMenuButton<String>(
                        enabled: !_deletingPhotoIds.contains(photo.photoId),
                        onSelected: (value) {
                          if (value == 'view') _viewPhoto(photo);
                          if (value == 'delete') _deletePhoto(photo);
                        },
                        itemBuilder: (_) => [
                          if (photo.status == 'active')
                            const PopupMenuItem(
                                value: 'view', child: Text('View securely')),
                          const PopupMenuItem(
                              value: 'delete', child: Text('Delete')),
                        ],
                      ),
                    ),
                  )),
            const SizedBox(height: 24),
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.shield_outlined),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Profile photos are separate from the Private Vault. Intimate/private media sharing remains disabled while its additional consent and safety controls are being completed.',
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProtectedPhotoViewer extends StatefulWidget {
  const _ProtectedPhotoViewer({required this.requestAccess});

  final Future<Uri> Function() requestAccess;

  @override
  State<_ProtectedPhotoViewer> createState() => _ProtectedPhotoViewerState();
}

class _ProtectedPhotoViewerState extends State<_ProtectedPhotoViewer> {
  late Future<Uri> _request;

  @override
  void initState() {
    super.initState();
    _request = Future.sync(widget.requestAccess);
  }

  void _retry(Future<Uri> failedRequest) {
    if (!identical(failedRequest, _request)) return;
    final next = Future.sync(widget.requestAccess);
    setState(() {
      _request = next;
    });
  }

  Widget _failure(Future<Uri> request) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'This protected photo could not be loaded.',
            textAlign: TextAlign.center,
          ),
          TextButton(
            onPressed: () => _retry(request),
            child: const Text('Retry photo'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: FutureBuilder<Uri>(
                // A retry must not retain the previous delivery URL.
                key: ObjectKey(request),
                future: request,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.all(20),
                      child: CircularProgressIndicator(
                        semanticsLabel: 'Loading protected photo',
                      ),
                    );
                  }
                  final url = snapshot.data;
                  if (snapshot.hasError || url == null) {
                    return _failure(request);
                  }
                  return InteractiveViewer(
                    child: Image.network(
                      url.toString(),
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => _failure(request),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'This viewing link is temporary and is not stored in your public profile.',
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
