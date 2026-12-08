import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../config/discovery_options.dart';
import '../../services/profile_service.dart';
import '../../services/ugc_text_policy.dart';
import '../../widgets/sky_app_bar.dart';

typedef OnboardingUidProvider = String? Function();

typedef OnboardingSaveProfile = Future<void> Function(
  String uid,
  Map<String, dynamic> values,
);

typedef OnboardingCompleteProfile = Future<void> Function(String uid);

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.onComplete,
    this.uidProvider,
    this.saveProfile,
    this.completeOnboarding,
  });

  final VoidCallback onComplete;
  final OnboardingUidProvider? uidProvider;
  final OnboardingSaveProfile? saveProfile;
  final OnboardingCompleteProfile? completeOnboarding;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _page = PageController();
  ProfileService? _profileService;
  final _name = TextEditingController();
  final _age = TextEditingController();
  final _city = TextEditingController();
  final _region = TextEditingController();
  final _gender = TextEditingController();
  final _pronouns = TextEditingController();
  final _orientation = TextEditingController();
  final _bio = TextEditingController();
  final _lookingFor = TextEditingController();
  final _selfDescription = TextEditingController();
  static const _structureStep = 2;
  static const _maxStructureLength = 120;
  int _step = 0;
  bool _busy = false;
  String? _structure;
  bool get _usesSelfDescription =>
      _structure == selfDescribedRelationshipStructure;

  String? _structureDescriptionError() {
    if (!_usesSelfDescription) return null;
    final text = _selfDescription.text.trim();
    if (text.isEmpty) {
      return 'Enter your relationship structure in your own words.';
    }
    if (text.length > _maxStructureLength) {
      return 'Keep your description to 120 characters or fewer.';
    }
    return UgcTextPolicy.violationFor(text);
  }

  final Set<String> _intentions = {};
  bool _openToConnections = false;
  String _profileVisibility = 'hidden';
  String _mapVisibility = 'private';

  @override
  void dispose() {
    _page.dispose();
    _name.dispose();
    _age.dispose();
    _city.dispose();
    _region.dispose();
    _gender.dispose();
    _pronouns.dispose();
    _orientation.dispose();
    _bio.dispose();
    _lookingFor.dispose();
    _selfDescription.dispose();
    super.dispose();
  }

  void _next() {
    if (_step == _structureStep) {
      final error = _structureDescriptionError();
      if (error != null) {
        _showMessage(error);
        return;
      }
    }
    if (_step < 5) {
      setState(() => _step++);
      _page.nextPage(
          duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    } else {
      _finish();
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 88),
      ),
    );
  }

  Future<void> _finish() async {
    final injectedUidProvider = widget.uidProvider;
    final uid = injectedUidProvider != null
        ? injectedUidProvider()
        : FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    final age = int.tryParse(_age.text.trim());
    if (_name.text.trim().isEmpty ||
        age == null ||
        _structure == null ||
        _intentions.isEmpty) {
      _showMessage(
        'Please complete your name, age, relationship structure, '
        'and at least one intention.',
      );
      return;
    }
    if (age < 18) {
      _showMessage('Polycircle is for adults age 18 and older.');
      return;
    }
    if (age > 120) {
      _showMessage('Please enter a valid age.');
      return;
    }

    final structureError = _structureDescriptionError();
    if (structureError != null) {
      _showMessage(structureError);
      return;
    }

    final values = <String, dynamic>{
      'displayName': _name.text.trim(),
      'age': age,
      'city': _city.text.trim(),
      'region': _region.text.trim(),
      'bio': _bio.text.trim(),
      'headline': '',
      'genderIdentity': _gender.text.trim(),
      'pronouns': _pronouns.text.trim(),
      'orientation': _orientation.text.trim(),
      'customIdentityTags': <String>[],
      'relationshipStructure':
          _usesSelfDescription ? _selfDescription.text.trim() : _structure,
      'relationshipStatus': '',
      'partnered': false,
      'openToConnections': _openToConnections,
      'intentionTags': _intentions.toList(),
      'interests': <String>[],
      'lookingForNote': _lookingFor.text.trim(),
      'ageMin': 18,
      'ageMax': 99,
      'distanceRadius': defaultDiscoverDistanceMiles,
      'preferredStructures': <String>[],
      'preferredIntentions': <String>[],
      'profileVisibility': _profileVisibility,
      'mapVisibility': _mapVisibility,
    };

    setState(() => _busy = true);
    try {
      final injectedSaveProfile = widget.saveProfile;
      if (injectedSaveProfile != null) {
        await injectedSaveProfile(uid, values);
      } else {
        _profileService ??= ProfileService();
        await _profileService!.saveProfile(uid, values);
      }

      final injectedCompleteOnboarding = widget.completeOnboarding;
      if (injectedCompleteOnboarding != null) {
        await injectedCompleteOnboarding(uid);
      } else {
        _profileService ??= ProfileService();
        await _profileService!.completeOnboarding(uid);
      }
      if (!mounted) return;
      widget.onComplete();
    } catch (error, stackTrace) {
      if (kDebugMode) {
        debugPrint('Onboarding save failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      if (mounted) {
        _showMessage(
          'We could not finish setting up your profile. '
          'Your answers are still here—please try again.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _field(
    TextEditingController c,
    String label, {
    TextInputType? keyboard,
    int? maxLength,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: TextField(
          controller: c,
          keyboardType: keyboard,
          maxLength: maxLength,
          decoration: InputDecoration(labelText: label),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      _OnboardingPage(
          title: 'Start with you',
          subtitle:
              'Use the name you want people in your circle to know you by.',
          children: [
            _field(_name, 'Display name', maxLength: 80),
            _field(_age, 'Age (18+)',
                keyboard: TextInputType.number, maxLength: 3),
            _field(_city, 'City', maxLength: 100),
            _field(_region, 'State / region', maxLength: 100),
          ]),
      _OnboardingPage(
          title: 'How do you identify?',
          subtitle:
              'Your identity belongs to you. Self-described answers are welcome.',
          children: [
            _field(_gender, 'Gender identity', maxLength: 100),
            _field(_pronouns, 'Pronouns', maxLength: 100),
            _field(_orientation, 'Orientation', maxLength: 100),
          ]),
      _OnboardingPage(
          title: 'How do you connect?',
          subtitle:
              'Choose the relationship structure that best describes you right now. You can change this later.',
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: relationshipStructureOptions
                  .map((s) => ChoiceChip(
                        label: Text(s),
                        selected: _structure == s,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() => _structure = s),
                      ))
                  .toList(),
            ),
            if (_usesSelfDescription) ...[
              const SizedBox(height: 16),
              _field(
                _selfDescription,
                'Your relationship structure',
                maxLength: _maxStructureLength,
              ),
            ],
          ]),
      _OnboardingPage(
          title: 'What are you hoping to find?',
          subtitle: 'Choose as many as feel right.',
          children: [
            Wrap(
                spacing: 8,
                runSpacing: 8,
                children: connectionIntentionOptions
                    .map((i) => FilterChip(
                          label: Text(i),
                          selected: _intentions.contains(i),
                          onSelected: _busy
                              ? null
                              : (selected) => setState(() => selected
                                  ? _intentions.add(i)
                                  : _intentions.remove(i)),
                        ))
                    .toList()),
          ]),
      _OnboardingPage(
          title: 'Tell your circle a little more',
          subtitle: 'Keep it genuine. You can always edit this later.',
          children: [
            _field(_bio, 'About me', maxLength: 1500),
            _field(_lookingFor, 'What are you looking for?', maxLength: 1200),
            const ListTile(
                title: Text('Relationship cards come next'),
                subtitle: Text(
                    'After onboarding, Circle lets you represent important relationships with individual privacy controls.')),
          ]),
      _OnboardingPage(
          title: 'Who can see you?',
          subtitle:
              'You start private. Open up here only if you want to — you can change any of this later from your profile.',
          children: [
            DropdownButtonFormField<String>(
              initialValue: _profileVisibility,
              decoration:
                  const InputDecoration(labelText: 'Profile visibility'),
              items: const [
                DropdownMenuItem(
                    value: 'public',
                    child: Text('Public to signed-in members')),
                DropdownMenuItem(value: 'hidden', child: Text('Hidden')),
                DropdownMenuItem(
                    value: 'matches_only', child: Text('Connections only')),
              ],
              onChanged: _busy
                  ? null
                  : (value) =>
                      setState(() => _profileVisibility = value ?? 'hidden'),
            ),
            const SizedBox(height: 8),
            const Text(
              'Hidden — nobody can find or view your profile. Connections only — only people you have connected with can view it. Public — signed-in members can view it.',
            ),
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Open to new connections'),
              subtitle: const Text(
                  'You appear in Discover only when your profile is Public and this is on.'),
              value: _openToConnections,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _openToConnections = value),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _mapVisibility,
              decoration: const InputDecoration(labelText: 'Circle visibility'),
              items: const [
                DropdownMenuItem(value: 'public', child: Text('Public')),
                DropdownMenuItem(
                    value: 'matches_only', child: Text('Connections only')),
                DropdownMenuItem(value: 'private', child: Text('Private')),
              ],
              onChanged: _busy
                  ? null
                  : (value) =>
                      setState(() => _mapVisibility = value ?? 'private'),
            ),
            const SizedBox(height: 8),
            const Text(
              'This controls who can open your Circle view from your profile.',
            ),
          ]),
    ];

    return Scaffold(
      appBar: SkyAppBar(title: const Text('Create your Polycircle')),
      body: SafeArea(
          child: Column(children: [
        LinearProgressIndicator(value: (_step + 1) / pages.length),
        Expanded(
            child: PageView(
                controller: _page,
                physics: const NeverScrollableScrollPhysics(),
                children: pages)),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            if (_step > 0)
              TextButton(
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _step--);
                        _page.previousPage(
                            duration: const Duration(milliseconds: 250),
                            curve: Curves.easeOut);
                      },
                child: const Text('Back'),
              ),
            const Spacer(),
            FilledButton(
                onPressed: _busy ? null : _next,
                child: Text(_busy
                    ? 'Saving…'
                    : (_step == pages.length - 1
                        ? 'Enter Polycircle'
                        : 'Continue'))),
          ]),
        ),
      ])),
    );
  }
}

class _OnboardingPage extends StatelessWidget {
  const _OnboardingPage(
      {required this.title, required this.subtitle, required this.children});
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(title, style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          Text(subtitle),
          const SizedBox(height: 24),
          ...children,
        ],
      );
}
