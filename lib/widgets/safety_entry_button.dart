import 'package:flutter/material.dart';

/// The labeled Safety entry: the shield icon plus the word "Safety".
///
/// Founder refinement, 2026-12-07: on his device the shield entry
/// rendered muted against the dark header band and he missed it at
/// first glance. In his words that is a safety concern, not a style
/// note — a safety control that can't be seen is a safety failure.
/// Every header that carries the Safety entry therefore carries it
/// LABELED and high-contrast (near-white on the dark band), in the
/// same placement it has always had. The tooltip stays
/// 'Safety center', the destination this entry opens.
class SafetyEntryButton extends StatelessWidget {
  const SafetyEntryButton({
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
      message: 'Safety center',
      child: TextButton.icon(
        key: const ValueKey('safety-entry-button'),
        onPressed: onPressed,
        icon: const Icon(Icons.shield_outlined, size: 20),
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
          child: const Text('Safety'),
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
