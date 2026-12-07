import 'package:flutter/material.dart';

/// The labeled Learn entry: the book icon plus the word "Learn".
///
/// Founder direction, 2026-12-07: the PR #103 single entry point —
/// an icon-only book button in the Profile header — could not be
/// found on the founder's device test, so every tab header now
/// carries this same labeled entry. One tap opens the Learn screen.
/// The label is the point: an icon alone was not discoverable.
/// Refinement, same day: the founder then missed the book at first
/// glance because it rendered muted purple against the purple
/// header band, so callers pass a high-contrast near-white
/// foreground (Colors.white on the shell band, the dark theme's
/// textPrimary 0xFFF8F1FF in the Discover/My Circle headers) —
/// never a muted purple-on-purple.
class LearnEntryButton extends StatelessWidget {
  const LearnEntryButton({
    super.key,
    required this.onPressed,
    this.foregroundColor,
    this.backgroundColor,
    this.borderColor,
  });

  final VoidCallback onPressed;
  final Color? foregroundColor;
  final Color? backgroundColor;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Learn',
      child: TextButton.icon(
        key: const ValueKey('learn-entry-button'),
        onPressed: onPressed,
        icon: const Icon(Icons.menu_book_outlined, size: 20),
        // The label keeps a fixed size: at a 200% system text
        // scale the labeled header entries would otherwise
        // overflow a 320px header (measured 405px of AppBar
        // actions in a 320px bar). The 44px minimum touch
        // target is unchanged; content screens still scale
        // with the system setting.
        label: MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.noScaling),
          child: const Text('Learn'),
        ),
        style: TextButton.styleFrom(
          foregroundColor: foregroundColor,
          backgroundColor: backgroundColor,
          side: borderColor == null ? null : BorderSide(color: borderColor!),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          minimumSize: const Size(0, 44),
        ),
      ),
    );
  }
}
