import 'package:firebase_auth/firebase_auth.dart';

import 'callable_http.dart';

/// The member's own who-viewed-your-planet setting (checklist P10),
/// exactly as the backend projects it. The default is OFF — an absent
/// settings document means the same thing server-side, so this default
/// is safe to apply before (or instead of) a successful load.
class ProfileViewSettings {
  const ProfileViewSettings({this.viewsSharingEnabled = false});

  /// Reciprocal opt-in: when on, people whose profiles this member
  /// views can see that they viewed them, and this member can see who
  /// viewed them. Always both ways; there is no one-way value.
  final bool viewsSharingEnabled;

  factory ProfileViewSettings.fromMap(Map<String, dynamic> data) {
    return ProfileViewSettings(
      viewsSharingEnabled: data['viewsSharingEnabled'] == true,
    );
  }
}

/// One person in the owner's viewers list, as projected by
/// listMyProfileViewers. The backend re-gates every row against both
/// people's current settings before projecting it, and the only
/// temporal fact it ever sends is [recencyBucket] — never a timestamp.
class ProfileViewer {
  const ProfileViewer({
    required this.uid,
    required this.displayName,
    required this.recencyBucket,
    required this.profile,
  });

  final String uid;
  final String displayName;

  /// 'today', 'this_week', or 'earlier' — coarse by design.
  final String recencyBucket;

  /// The viewer's profile projection, the same shape the connections
  /// list carries; opening it goes through ProfileDetailScreen, the
  /// existing full-profile path.
  final Map<String, dynamic> profile;

  /// The plain-word label for the bucket. Unknown values fall back to
  /// the least precise label rather than inventing detail.
  String get recencyLabel => switch (recencyBucket) {
        'today' => 'Today',
        'this_week' => 'This week',
        _ => 'Earlier',
      };

  factory ProfileViewer.fromMap(Map<String, dynamic> data) {
    final profile = Map<String, dynamic>.from(data);
    final name = data['displayName']?.toString().trim() ?? '';
    return ProfileViewer(
      uid: data['uid']?.toString() ?? '',
      displayName: name.isEmpty ? 'Member' : name,
      recencyBucket: data['recencyBucket']?.toString() ?? 'earlier',
      profile: profile,
    );
  }
}

/// The listMyProfileViewers projection: the caller's own setting flag
/// plus the gated rows. When the flag is false the list is always
/// empty — the backend projects no person data at all.
class ProfileViewersResult {
  const ProfileViewersResult({
    required this.viewsSharingEnabled,
    required this.viewers,
  });

  final bool viewsSharingEnabled;
  final List<ProfileViewer> viewers;
}

/// Client for the P10 profile-views callables. Recording is
/// fire-and-forget by design (see [recordProfileView]); reads go
/// through the trusted projections only — the raw collections are
/// functions-only in Firestore rules.
class ProfileViewsService {
  ProfileViewsService({FirebaseAuth? auth})
      : _auth = auth ?? FirebaseAuth.instance;

  final FirebaseAuth _auth;

  bool get _signedIn => _auth.currentUser != null;

  Future<ProfileViewSettings> loadMySettings() async {
    final data = await callFunction('getMyProfileViewSettings');
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    return ProfileViewSettings.fromMap(resultData);
  }

  Future<ProfileViewSettings> updateMySettings({
    required bool viewsSharingEnabled,
  }) async {
    final data = await callFunction('updateMyProfileViewSettings', {
      'viewsSharingEnabled': viewsSharingEnabled,
    });
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    return ProfileViewSettings.fromMap(resultData);
  }

  /// Records that the signed-in member opened [ownerUid]'s full
  /// profile. Best-effort and silent: the backend records only when
  /// the member's own views-sharing setting is on and every other gate
  /// passes, and a failed or refused record must never disturb the
  /// profile the member is actually looking at — the absence of a
  /// record is the privacy-preserving outcome, not an error.
  Future<void> recordProfileView(String ownerUid) async {
    if (!_signedIn) return;
    if (ownerUid.isEmpty || ownerUid == _auth.currentUser?.uid) return;
    try {
      await callFunction('recordProfileView', {'ownerUid': ownerUid});
    } catch (_) {
      // Viewing a profile never blocks on view recording.
    }
  }

  Future<ProfileViewersResult> loadMyViewers() async {
    final data = await callFunction('listMyProfileViewers');
    final resultData = data is Map
        ? Map<String, dynamic>.from(data)
        : const <String, dynamic>{};
    final raw = resultData['viewers'];
    return ProfileViewersResult(
      viewsSharingEnabled: resultData['viewsSharingEnabled'] == true,
      viewers: raw is List
          ? raw
              .whereType<Map>()
              .map((entry) =>
                  ProfileViewer.fromMap(Map<String, dynamic>.from(entry)))
              .where((viewer) => viewer.uid.isNotEmpty)
              .toList(growable: false)
          : const [],
    );
  }
}
