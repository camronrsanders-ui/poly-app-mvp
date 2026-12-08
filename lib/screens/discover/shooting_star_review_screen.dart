import 'package:flutter/material.dart';

import '../../services/profile_media_service.dart';
import '../../services/shooting_star_service.dart';
import '../../widgets/shooting_star_flight.dart';
import '../../widgets/sky_app_bar.dart';

/// The shooting-star review screen (checklist D9): someone sent the
/// signed-in member a shooting star. On open, the star flies in across
/// the night-sky band into this profile; the member chooses Connect or
/// Pass. Pass asks nothing further. A decline is silent — the sender is
/// never notified; they see only their own sent-star state.
class ShootingStarReviewScreen extends StatefulWidget {
  const ShootingStarReviewScreen({
    super.key,
    required this.star,
    this.repository,
    this.loadVisiblePhotos,
  });

  final ShootingStarReceived star;
  final ShootingStarRepository? repository;
  final Future<List<VisibleProfilePhoto>> Function(String uid)?
      loadVisiblePhotos;

  @override
  State<ShootingStarReviewScreen> createState() =>
      _ShootingStarReviewScreenState();
}

class _ShootingStarReviewScreenState extends State<ShootingStarReviewScreen> {
  late final ShootingStarRepository _repository;
  late final Future<List<VisibleProfilePhoto>> _photoFuture;
  bool _acting = false;

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? ShootingStarService();
    final loader =
        widget.loadVisiblePhotos ?? ProfileMediaService().listVisiblePhotos;
    _photoFuture = Future.sync(() => loader(widget.star.fromUid));
  }

  String _text(String key) => widget.star.profile[key]?.toString().trim() ?? '';

  List<String> _strings(String key) {
    final raw = widget.star.profile[key];
    if (raw is! List) return const [];
    return raw
        .whereType<String>()
        .where((item) => item.trim().isNotEmpty)
        .toList(growable: false);
  }

  Future<void> _respond(bool accept) async {
    if (_acting) return;
    setState(() => _acting = true);
    try {
      await _repository.respondToStar(widget.star.fromUid, accept: accept);
      if (!mounted) return;
      Navigator.of(context).pop(accept ? 'connected' : 'declined');
    } catch (_) {
      if (!mounted) return;
      setState(() => _acting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not record your answer right now.'),
        ),
      );
    }
  }

  Widget _photoArea() {
    return FutureBuilder<List<VisibleProfilePhoto>>(
      future: _photoFuture,
      builder: (context, snapshot) {
        final photos = snapshot.data ?? const <VisibleProfilePhoto>[];
        if (photos.isNotEmpty) {
          return ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Image.network(
              photos.first.url.toString(),
              height: 300,
              width: double.infinity,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => _photoFallback(),
            ),
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const SizedBox(
            height: 160,
            child: Center(
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading profile photo',
              ),
            ),
          );
        }
        return _photoFallback();
      },
    );
  }

  Widget _photoFallback() {
    final name = widget.star.displayName;
    final initial = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    return Container(
      height: 160,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const RadialGradient(
          center: Alignment(-0.35, -0.4),
          radius: 0.95,
          colors: [
            Color(0xFF68418A),
            Color(0xFF321A43),
            Color(0xFF130B1B),
          ],
        ),
      ),
      child: Center(
        child: Text(
          initial,
          style: const TextStyle(
            fontSize: 56,
            fontWeight: FontWeight.w700,
            color: Color(0xFFE8D7F9),
          ),
        ),
      ),
    );
  }

  Widget _chips(List<String> values) {
    if (values.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: values
          .map((value) => Chip(label: Text(value)))
          .toList(growable: false),
    );
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.star.profile;
    final name = widget.star.displayName;
    final age = profile['age'];
    final headline = _text('headline');
    final city = _text('city');
    final bio = _text('bio');
    final structure = _text('relationshipStructure');
    return Scaffold(
      appBar: const SkyAppBar(title: Text('A shooting star for you')),
      body: Column(
        children: [
          const ShootingStarFlight(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              children: [
                _photoArea(),
                const SizedBox(height: 16),
                Text(
                  age is num ? '$name, ${age.toInt()}' : name,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                if (headline.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    headline,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
                if (city.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(city, style: Theme.of(context).textTheme.bodyMedium),
                ],
                if (structure.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _chips([structure]),
                ],
                if (bio.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(bio, style: Theme.of(context).textTheme.bodyLarge),
                ],
                const SizedBox(height: 12),
                _chips(_strings('intentionTags')),
                const SizedBox(height: 8),
                _chips(_strings('interests')),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
              child: Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: OutlinedButton.icon(
                      key: const ValueKey('shooting-star-pass'),
                      onPressed: _acting ? null : () => _respond(false),
                      icon: const Icon(Icons.close_rounded, size: 19),
                      label: const Text('Pass', softWrap: false),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    flex: 7,
                    child: FilledButton.icon(
                      key: const ValueKey('shooting-star-connect'),
                      onPressed: _acting ? null : () => _respond(true),
                      icon: _acting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(Icons.star_rounded),
                      label: Text(_acting ? 'Working…' : 'Connect'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
