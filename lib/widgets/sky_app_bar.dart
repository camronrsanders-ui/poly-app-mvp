import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import 'orbit_night_sky.dart';

/// The night-sky header band for pushed routes (Cycle 4 §3.2).
///
/// The tab shell (main_shell.dart) and the Learn pages already wear the
/// sky band; this is the same treatment as one shared definition for
/// every other primary surface the spec names — Messages conversations,
/// Profile surfaces, the Safety Center, Onboarding. The band is the
/// shared OrbitNightSky (static: drift is off by default, so the sky
/// never animates behind reading, §3.2 rule 3), and the AppBar subtree
/// resolves the dark theme so title text, icons, and any token-reading
/// title widget render in the light foreground the band requires, in
/// both app themes (§3.2 rule 4: contrast on the sky is by
/// construction, not assumed). Content below the band keeps the
/// ambient theme and its calm surface tokens — the sky stays in the
/// frame, never behind the words.
class SkyAppBar extends StatelessWidget implements PreferredSizeWidget {
  const SkyAppBar({
    super.key,
    required this.title,
    this.actions,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.titleSpacing,
    this.centerTitle,
  });

  final Widget title;
  final List<Widget>? actions;
  final Widget? leading;
  final bool automaticallyImplyLeading;
  final double? titleSpacing;
  final bool? centerTitle;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.dark,
      child: AppBar(
        title: title,
        actions: actions,
        leading: leading,
        automaticallyImplyLeading: automaticallyImplyLeading,
        titleSpacing: titleSpacing,
        centerTitle: centerTitle,
        flexibleSpace: const OrbitNightSky(),
      ),
    );
  }
}
