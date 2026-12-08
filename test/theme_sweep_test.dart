import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/theme/app_theme.dart';
import 'package:polycircle/widgets/orbit_night_sky.dart';
import 'package:polycircle/widgets/sky_app_bar.dart';

// Cycle 4 §3.2 rule 2 + §3.4 (ticket C4-4): one forced-dark modal
// theme app-wide, and the night-sky header band on the pushed routes
// the spec names. These tests pin the theme-level half; the surface
// sweep itself is pinned by tests/contracts/theme_sweep_contract.
void main() {
  group('modal component themes are pinned to the dark tokens', () {
    for (final entry in <String, ThemeData Function()>{
      'light app theme': () => AppTheme.light,
      'dark app theme': () => AppTheme.dark,
    }.entries) {
      test(entry.key, () {
        final theme = entry.value();
        expect(
          theme.dialogTheme.backgroundColor,
          PolycircleColors.dark.surface,
        );
        expect(
          theme.dialogTheme.titleTextStyle?.color,
          PolycircleColors.dark.textPrimary,
        );
        expect(
          theme.dialogTheme.contentTextStyle?.color,
          PolycircleColors.dark.textSecondary,
        );
        expect(
          theme.bottomSheetTheme.backgroundColor,
          PolycircleColors.dark.surface,
        );
        expect(
          theme.bottomSheetTheme.modalBackgroundColor,
          PolycircleColors.dark.surface,
        );
        expect(theme.popupMenuTheme.color, PolycircleColors.dark.surfaceRaised);
        expect(
          theme.popupMenuTheme.textStyle?.color,
          PolycircleColors.dark.textPrimary,
        );
        // Material 3 menu items read labelTextStyle; pin its enabled
        // and disabled resolutions to the dark foreground tokens.
        expect(
          theme.popupMenuTheme.labelTextStyle?.resolve({})?.color,
          PolycircleColors.dark.textPrimary,
        );
        expect(
          theme.popupMenuTheme.labelTextStyle
              ?.resolve({WidgetState.disabled})?.color,
          PolycircleColors.dark.textSecondary,
        );
      });
    }
  });

  testWidgets(
    'a darkModal dialog renders dark chrome and dark content '
    'under the light app theme',
    (tester) async {
      Brightness? contentBrightness;
      Color? contentSurface;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AppTheme.darkModal(
                  Builder(
                    builder: (dialogContext) {
                      contentBrightness = Theme.of(dialogContext).brightness;
                      contentSurface =
                          PolycircleColors.of(dialogContext).surface;
                      return const AlertDialog(
                        title: Text('Dialog title'),
                        content: Text('Dialog body'),
                      );
                    },
                  ),
                ),
              ),
              child: const Text('open dialog'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open dialog'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(contentBrightness, Brightness.dark);
      expect(contentSurface, PolycircleColors.dark.surface);
      // The dialog's own surface Material is the outermost Material in
      // the Dialog subtree; it must be the dark surface token, not the
      // light theme's white.
      final surfaceMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(Dialog),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(surfaceMaterial.color, PolycircleColors.dark.surface);
    },
  );

  testWidgets(
    'a darkModal bottom sheet renders dark chrome and dark content '
    'under the light app theme',
    (tester) async {
      Brightness? contentBrightness;
      Color? contentSurface;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                builder: (_) => AppTheme.darkModal(
                  Builder(
                    builder: (sheetContext) {
                      contentBrightness = Theme.of(sheetContext).brightness;
                      contentSurface =
                          PolycircleColors.of(sheetContext).surface;
                      return const SizedBox(
                        height: 120,
                        child: Center(child: Text('Sheet body')),
                      );
                    },
                  ),
                ),
              ),
              child: const Text('open sheet'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open sheet'));
      await tester.pumpAndSettle();

      expect(find.text('Sheet body'), findsOneWidget);
      expect(contentBrightness, Brightness.dark);
      expect(contentSurface, PolycircleColors.dark.surface);
      final sheetMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(sheetMaterial.color, PolycircleColors.dark.surface);
    },
  );

  testWidgets(
    'SkyAppBar wears the night sky with a light title '
    'under the light app theme',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const Scaffold(
            appBar: SkyAppBar(title: Text('Safety center')),
          ),
        ),
      );

      expect(find.byType(OrbitNightSky), findsOneWidget);
      final titleElement = tester.element(find.text('Safety center'));
      expect(
        DefaultTextStyle.of(titleElement).style.color,
        PolycircleColors.dark.textPrimary,
      );
    },
  );

  testWidgets(
    'an opened popup menu under the light app theme renders the dark '
    'surface with a light label',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: PopupMenuButton<String>(
              itemBuilder: (context) => const [
                PopupMenuItem<String>(
                  value: 'entry',
                  child: Text('Menu entry'),
                ),
              ],
              child: const Text('open menu'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open menu'));
      await tester.pumpAndSettle();

      final item = find.text('Menu entry');
      expect(item, findsOneWidget);
      final menuMaterials = tester.widgetList<Material>(
        find.ancestor(of: item, matching: find.byType(Material)),
      );
      expect(
        menuMaterials.map((material) => material.color),
        contains(PolycircleColors.dark.surfaceRaised),
      );
      expect(
        DefaultTextStyle.of(tester.element(item)).style.color,
        PolycircleColors.dark.textPrimary,
      );
    },
  );
}
