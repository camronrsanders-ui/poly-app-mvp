import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/screens/profile/profile_detail_screen.dart';
import 'package:polycircle/screens/profile/profile_screen.dart';
import 'package:polycircle/screens/profile/profile_viewers_screen.dart';
import 'package:polycircle/services/profile_media_service.dart';
import 'package:polycircle/services/profile_views_service.dart';

// Who-viewed-your-planet (checklist P10) — client half.
//
// The server gates are pinned in the functions suite and the
// contracts; these widget tests pin what the member experiences: the
// OFF state is an explainer with the turn-on control and never a
// list; the ON state shows viewers with coarse recency words only;
// turning the setting off clears the list on the spot; and opening a
// full profile — and only a full profile — fires the record hook.

ProfileViewer _viewer({
  required String uid,
  required String name,
  required String bucket,
}) =>
    ProfileViewer(
      uid: uid,
      displayName: name,
      recencyBucket: bucket,
      profile: <String, dynamic>{'uid': uid, 'displayName': name},
    );

Future<void> _pumpViewers(
  WidgetTester tester, {
  required ProfileViewSettingsLoader loadSettings,
  required ProfileViewSettingsSaver saveSettings,
  required ProfileViewersLoader loadViewers,
  ProfileViewerPhotosLoader? loadVisiblePhotos,
  ProfileViewerOpenAction? openProfile,
}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: ProfileViewersScreen.test(
        loadSettings: loadSettings,
        saveSettings: saveSettings,
        loadViewers: loadViewers,
        loadVisiblePhotos: loadVisiblePhotos ??
            (ownerUid) async => const <VisibleProfilePhoto>[],
        openProfile: openProfile,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('P10 service models fail closed', () {
    test('settings default OFF and only an explicit true is on', () {
      expect(
          ProfileViewSettings.fromMap(const {}).viewsSharingEnabled, isFalse);
      expect(
        ProfileViewSettings.fromMap(const {'viewsSharingEnabled': 'true'})
            .viewsSharingEnabled,
        isFalse,
      );
      expect(
        ProfileViewSettings.fromMap(const {'viewsSharingEnabled': true})
            .viewsSharingEnabled,
        isTrue,
      );
    });

    test('recency labels are the coarse words, never a time', () {
      expect(
          _viewer(uid: 'a', name: 'A', bucket: 'today').recencyLabel, 'Today');
      expect(
        _viewer(uid: 'a', name: 'A', bucket: 'this_week').recencyLabel,
        'This week',
      );
      expect(
        _viewer(uid: 'a', name: 'A', bucket: 'earlier').recencyLabel,
        'Earlier',
      );
      expect(
        _viewer(uid: 'a', name: 'A', bucket: 'something-else').recencyLabel,
        'Earlier',
      );
    });
  });

  group('P10 viewers screen — OFF state', () {
    testWidgets('shows the reciprocal explainer and no list', (tester) async {
      var viewersLoaded = false;
      await _pumpViewers(
        tester,
        loadSettings: () async => const ProfileViewSettings(),
        saveSettings: ({required viewsSharingEnabled}) async =>
            ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
        loadViewers: () async {
          viewersLoaded = true;
          return const ProfileViewersResult(
            viewsSharingEnabled: false,
            viewers: [],
          );
        },
      );
      expect(find.text('Profile views are off'), findsOneWidget);
      expect(find.text('Share my profile views'), findsOneWidget);
      expect(find.textContaining("It's always both ways."), findsOneWidget);
      expect(
        find.textContaining('your views are never recorded'),
        findsOneWidget,
      );
      // OFF means the list is never even requested for display.
      expect(viewersLoaded, isFalse);
      final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
      expect(tile.value, isFalse);
    });

    testWidgets('turning it on loads and shows the viewers', (tester) async {
      bool? savedValue;
      await _pumpViewers(
        tester,
        loadSettings: () async => const ProfileViewSettings(),
        saveSettings: ({required viewsSharingEnabled}) async {
          savedValue = viewsSharingEnabled;
          return ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled);
        },
        loadViewers: () async => ProfileViewersResult(
          viewsSharingEnabled: true,
          viewers: [_viewer(uid: 'mara', name: 'Mara', bucket: 'today')],
        ),
      );
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(savedValue, isTrue);
      expect(find.text('Mara'), findsOneWidget);
      expect(find.text('Viewed your planet · Today'), findsOneWidget);
      expect(find.text('Profile views are off'), findsNothing);
    });

    testWidgets('a failed settings load is honest, with a retry',
        (tester) async {
      await _pumpViewers(
        tester,
        loadSettings: () async => throw StateError('offline'),
        saveSettings: ({required viewsSharingEnabled}) async =>
            ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
        loadViewers: () async => const ProfileViewersResult(
          viewsSharingEnabled: false,
          viewers: [],
        ),
      );
      expect(
        find.text("Couldn't load your profile view settings"),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsOneWidget);
      // The default is never presented as a confirmed value.
      expect(find.byType(SwitchListTile), findsNothing);
    });
  });

  group('P10 viewers screen — ON state', () {
    testWidgets('lists viewers with coarse recency and opens profiles',
        (tester) async {
      Map<String, dynamic>? openedProfile;
      await _pumpViewers(
        tester,
        loadSettings: () async =>
            const ProfileViewSettings(viewsSharingEnabled: true),
        saveSettings: ({required viewsSharingEnabled}) async =>
            ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
        loadViewers: () async => ProfileViewersResult(
          viewsSharingEnabled: true,
          viewers: [
            _viewer(uid: 'mara', name: 'Mara', bucket: 'today'),
            _viewer(uid: 'devon', name: 'Devon', bucket: 'this_week'),
            _viewer(uid: 'ren', name: 'Ren', bucket: 'earlier'),
          ],
        ),
        loadVisiblePhotos: (ownerUid) async {
          if (ownerUid == 'ren') throw StateError('listing failed');
          return const <VisibleProfilePhoto>[];
        },
        openProfile: (profile) async => openedProfile = profile,
      );
      expect(find.text('Mara'), findsOneWidget);
      expect(find.text('Viewed your planet · Today'), findsOneWidget);
      expect(find.text('Viewed your planet · This week'), findsOneWidget);
      expect(find.text('Viewed your planet · Earlier'), findsOneWidget);
      // A failed photo listing is the distinct failed tile, never an
      // initial pretending to be the person's face state.
      expect(
        find.byKey(const ValueKey<String>('profile-viewer-photo-failed')),
        findsOneWidget,
      );
      await tester.tap(find.text('Mara'));
      await tester.pumpAndSettle();
      expect(openedProfile?['uid'], 'mara');
    });

    testWidgets('an empty list says so plainly', (tester) async {
      await _pumpViewers(
        tester,
        loadSettings: () async =>
            const ProfileViewSettings(viewsSharingEnabled: true),
        saveSettings: ({required viewsSharingEnabled}) async =>
            ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
        loadViewers: () async => const ProfileViewersResult(
          viewsSharingEnabled: true,
          viewers: [],
        ),
      );
      expect(
        find.textContaining('Nobody has viewed your planet yet'),
        findsOneWidget,
      );
    });

    testWidgets('turning it off clears the list on the spot', (tester) async {
      await _pumpViewers(
        tester,
        loadSettings: () async =>
            const ProfileViewSettings(viewsSharingEnabled: true),
        saveSettings: ({required viewsSharingEnabled}) async =>
            ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
        loadViewers: () async => ProfileViewersResult(
          viewsSharingEnabled: true,
          viewers: [_viewer(uid: 'mara', name: 'Mara', bucket: 'today')],
        ),
      );
      expect(find.text('Mara'), findsOneWidget);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(find.text('Mara'), findsNothing);
      expect(find.text('Profile views are off'), findsOneWidget);
    });

    testWidgets('a stale list response cannot undo turning sharing off',
        (tester) async {
      tester.view.physicalSize = const Size(1179, 2556);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final pending = Completer<ProfileViewersResult>();
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileViewersScreen.test(
            loadSettings: () async =>
                const ProfileViewSettings(viewsSharingEnabled: true),
            saveSettings: ({required viewsSharingEnabled}) async =>
                ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
            loadViewers: () => pending.future,
            loadVisiblePhotos: (ownerUid) async =>
                const <VisibleProfilePhoto>[],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The first list request is still in flight; the member turns
      // sharing off and the save succeeds.
      await tester.tap(find.byType(SwitchListTile));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Profile views are off'), findsOneWidget);

      // The older response finally lands, claiming sharing is ON
      // with a viewer in it. It describes the state from BEFORE the
      // change and must be dropped whole: no switch flip, no list.
      pending.complete(
        ProfileViewersResult(
          viewsSharingEnabled: true,
          viewers: [_viewer(uid: 'mara', name: 'Mara', bucket: 'today')],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Mara'), findsNothing);
      expect(find.text('Profile views are off'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
    });
  });

  group('P10 view recording', () {
    testWidgets('opening a full profile records exactly one view',
        (tester) async {
      final recorded = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileDetailScreen.test(
            profile: const <String, dynamic>{
              'uid': 'target-uid',
              'displayName': 'Target',
            },
            reportUser: ({
              required reportedUid,
              required reason,
              required details,
              required contentType,
              contentId,
              conversationId,
            }) async {},
            loadCircle: (ownerUid) async => const [],
            loadVisiblePhotos: (ownerUid) async =>
                const <VisibleProfilePhoto>[],
            recordView: (ownerUid) async => recorded.add(ownerUid),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(recorded, ['target-uid']);
    });

    testWidgets('no recorder seam means no recording attempt', (tester) async {
      // The .test constructor without recordView must stay inert —
      // the same stand-in rule the other seams follow.
      await tester.pumpWidget(
        MaterialApp(
          home: ProfileDetailScreen.test(
            profile: const <String, dynamic>{
              'uid': 'target-uid',
              'displayName': 'Target',
            },
            reportUser: ({
              required reportedUid,
              required reason,
              required details,
              required contentType,
              contentId,
              conversationId,
            }) async {},
            loadCircle: (ownerUid) async => const [],
            loadVisiblePhotos: (ownerUid) async =>
                const <VisibleProfilePhoto>[],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Target'), findsWidgets);
    });
  });

  group('P10 profile entry', () {
    testWidgets('returning from the viewers screen reloads the setting',
        (tester) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var loads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ProfileScreen.test(
              currentUid: 'member-1',
              loadProfile: (uid) async => <String, dynamic>{
                'displayName': 'Cam',
                'age': 30,
                'city': 'Somerville',
                'region': 'MA',
                'bio': 'Hello',
                'headline': 'Open connections',
                'genderIdentity': 'Man',
                'pronouns': 'he/him',
                'orientation': 'Gay',
                'relationshipStructure': 'Polyamorous',
                'relationshipStatus': 'Partnered',
                'partnered': true,
                'lookingForNote': 'Community',
                'interests': <String>[],
                'openToConnections': true,
                'profileVisibility': 'public',
                'mapVisibility': 'matches_only',
                'intentionTags': <String>[],
                'ageMin': 25,
                'ageMax': 45,
                'distanceRadius': 25,
                'preferredStructures': <String>[],
                'preferredIntentions': <String>[],
              },
              saveProfile: (uid, values) async {},
              managePhotosAction: () async {},
              signOutAction: () async {},
              deleteAccountAction: () async {},
              loadProfileViewSettings: () async {
                loads++;
                // The first load (this screen opening) says OFF; the
                // reload after returning from the viewers screen says
                // ON, as if the member turned it on over there.
                return ProfileViewSettings(viewsSharingEnabled: loads > 1);
              },
              saveProfileViewSettings: ({
                required viewsSharingEnabled,
              }) async =>
                  ProfileViewSettings(viewsSharingEnabled: viewsSharingEnabled),
              openProfileViewersAction: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      SwitchListTile sharingTile() => tester.widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Share my profile views'),
          );
      // The settings column is a lazy ListView: drag it until the
      // row is built, then read/tap it.
      Future<void> scrollUntilBuilt(Finder finder) async {
        for (var i = 0; i < 24 && finder.evaluate().isEmpty; i++) {
          await tester.drag(find.byType(ListView), const Offset(0, -400));
          await tester.pumpAndSettle();
        }
        expect(finder, findsOneWidget);
      }

      await scrollUntilBuilt(
        find.widgetWithText(SwitchListTile, 'Share my profile views'),
      );
      expect(sharingTile().value, isFalse);
      await scrollUntilBuilt(
        find.widgetWithText(ListTile, 'Who viewed your planet'),
      );
      await tester.tap(find.text('Who viewed your planet'));
      await tester.pumpAndSettle();
      // The visit happened AND this screen re-read the setting on
      // return, so its switch now tells the same truth as the
      // viewers screen the member just came back from.
      expect(loads, 2);
      expect(sharingTile().value, isTrue);
    });
  });
}
