import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../services/profile_media_service.dart';

/// The hold-to-peek gesture contract (Cycle 4 spec §1.6).
///
/// These are the only two numbers the peek gesture runs on, named
/// once here so the device pass can tune them in one place.
abstract final class OrbitPeekGesture {
  /// Continuous contact required before the peek appears. The
  /// platform long-press default (500 ms) reads as lag for a
  /// glance, so the founder's spec pins 300 ms.
  static const Duration holdThreshold = Duration(milliseconds: 300);

  /// Movement from the touch-down point that turns the touch into
  /// a drag before the threshold, and dismisses the peek (leaving
  /// the rest of the touch inert) after it.
  static const double slop = kTouchSlop;
}

/// The three states every person photo renders in (spec §6.1):
/// the real photo, the honest no-photo fallback, and a DISTINCT
/// failed treatment. The failed state never reuses the no-photo
/// treatment, and neither state carries a control — retry lives
/// in the focus panel and the profile, never on a glance surface.
enum PersonPhotoState { photo, noPhoto, failed }

/// The shared three-state person photo used by the peek card.
///
/// Mirrors the focus surfaces' photo behaviour: while the photo
/// list is still loading, the honest fallback tile shows (never a
/// spinner over a face); an empty list is "no photo"; a list error
/// or an image decode error is "photo failed", rendered distinctly.
/// There is deliberately no retry control here.
class ThreeStatePersonPhoto extends StatelessWidget {
  const ThreeStatePersonPhoto({
    super.key,
    required this.photoFuture,
    required this.displayName,
  });

  final Future<List<VisibleProfilePhoto>> photoFuture;
  final String displayName;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<VisibleProfilePhoto>>(
      future: photoFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const _FailedPhoto(key: ValueKey('person-photo-failed'));
        }
        final photos = snapshot.data ?? const <VisibleProfilePhoto>[];
        if (photos.isEmpty) {
          // Still loading also lands here until the future
          // completes: the fallback tile is the honest stand-in,
          // exactly as on the planets themselves.
          return _NoPhoto(
            key: const ValueKey('person-photo-none'),
            displayName: displayName,
          );
        }
        return Image.network(
          photos.first.url.toString(),
          key: const ValueKey('person-photo-image'),
          width: double.infinity,
          height: double.infinity,
          fit: BoxFit.cover,
          cacheWidth: (256 * MediaQuery.devicePixelRatioOf(context))
              .ceil()
              .clamp(128, 512),
          errorBuilder: (_, __, ___) =>
              const _FailedPhoto(key: ValueKey('person-photo-failed')),
        );
      },
    );
  }
}

class _NoPhoto extends StatelessWidget {
  const _NoPhoto({super.key, required this.displayName});

  final String displayName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final initial = displayName.trim().isEmpty
        ? '?'
        : displayName.trim().characters.first.toUpperCase();
    return ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Text(
          initial,
          style: theme.textTheme.headlineMedium?.copyWith(
            color: colors.onSecondaryContainer,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}

class _FailedPhoto extends StatelessWidget {
  const _FailedPhoto({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ColoredBox(
      color: colors.errorContainer,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.broken_image_outlined,
              color: colors.onErrorContainer,
              size: 30,
            ),
            const SizedBox(height: 4),
            Text(
              'Photo unavailable',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colors.onErrorContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The quick-look card shell for hold-to-peek (spec §1.6).
///
/// A glance, not a surface: the card is excluded from the
/// semantics tree (everything it shows is already in the focus
/// panel and the roster, so screen-reader users lose nothing) and
/// it never takes a hit — nothing in the peek is tappable, and the
/// pointer that summoned it passes over it without arming anything.
class OrbitPeekCard extends StatelessWidget {
  const OrbitPeekCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 300),
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: colors.primary.withAlpha(69)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withAlpha(64),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}
