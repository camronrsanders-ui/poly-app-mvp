import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../content/learn_content.dart';
import '../../widgets/orbit_night_sky.dart';

/// Stage 1 Learn content: static educational content from
/// [LearnContent], presented as a constellation home — four section
/// cards in a fixed order, each opening its own section screen, so
/// any item's content is at most two taps from the home. No backend
/// surface and no progress tracking; term proposals and per-path
/// progress are Stage 2.
class LearnScreen extends StatelessWidget {
  const LearnScreen({super.key});

  Widget _sectionCard(
    BuildContext context, {
    required String name,
    required String description,
    required String count,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _StarClusterMotif(),
              const SizedBox(height: 10),
              Text(name, style: theme.textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(description),
              const SizedBox(height: 6),
              Text(count, style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final supportEntries = LearnContent.supportGroups.fold<int>(
      0,
      (total, group) => total + group.entries.length,
    );
    final microReads = LearnContent.learningPaths.fold<int>(
      0,
      (total, path) => total + path.reads.length,
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
      children: [
        _sectionCard(
          context,
          name: 'Support & crisis help',
          description: 'Crisis lines and support organizations. '
              'Free, confidential help, day or night.',
          count: '${LearnContent.crisisResources.length} crisis lines '
              '· $supportEntries support entries',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const SupportSectionScreen(),
            ),
          ),
        ),
        _sectionCard(
          context,
          name: 'Books',
          description: 'Books about polyamory and ethical '
              'non-monogamy, including Black and Latino authors.',
          count: '${LearnContent.books.length} books',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const BooksSectionScreen(),
            ),
          ),
        ),
        _sectionCard(
          context,
          name: 'Glossary',
          description: 'Plain-language definitions for relationship '
              'words.',
          count: '${LearnContent.glossary.length} terms',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const GlossarySectionScreen(),
            ),
          ),
        ),
        _sectionCard(
          context,
          name: 'Learning paths',
          description: 'Short guided paths of brief reads, a few '
              'minutes each.',
          count: '${LearnContent.learningPaths.length} paths '
              '· $microReads short reads',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const LearningPathsSectionScreen(),
            ),
          ),
        ),
      ],
    );
  }
}

/// Full-screen Learn page: the route pushed when a member opens Learn
/// from the book action at the top of the Profile screen or from the
/// Safety Center's 'Get help & learn'. Learn is not a
/// bottom-navigation tab — the bar stays at five destinations — so
/// the page carries its own scaffold and app bar, like the Safety
/// Center route. The app bar wears the shell's sky band (Cycle 4 §3):
/// the shared OrbitNightSky treatment with light foreground text,
/// over a plain surface body.
class LearnPage extends StatelessWidget {
  const LearnPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _skyAppBar(context, 'Learn'),
      body: const LearnScreen(),
    );
  }
}

/// The sky-band app bar shared by the Learn page and its section
/// screens, copied from the shell's pattern in main_shell.dart: the
/// OrbitNightSky band (drift off by default — static sky chrome)
/// with a light foreground, over plain surface content.
AppBar _skyAppBar(BuildContext context, String title) {
  return AppBar(
    title: Text(title),
    foregroundColor: Colors.white,
    iconTheme: const IconThemeData(color: Colors.white),
    titleTextStyle: Theme.of(context)
        .textTheme
        .titleLarge
        ?.copyWith(color: Colors.white),
    flexibleSpace: const OrbitNightSky(),
  );
}

/// A small decorative star cluster shown on each section card. It is
/// dressing around the words, never a replacement for them: hidden
/// from screen readers, with no text of its own.
class _StarClusterMotif extends StatelessWidget {
  const _StarClusterMotif();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Icon(Icons.star, size: 12, color: color),
          const SizedBox(width: 4),
          Icon(Icons.star, size: 20, color: color),
          const SizedBox(width: 4),
          Icon(Icons.star, size: 14, color: color),
        ],
      ),
    );
  }
}

/// Opens a tel:, sms:, or https: URI outside the app (dialer, the
/// member's messaging app, or their browser). If the device cannot
/// handle it, say so plainly — the contact text and URLs stay
/// visible on screen either way.
mixin _UriLauncher<T extends StatefulWidget> on State<T> {
  Future<void> _launchUri(String uri) async {
    var launched = false;
    try {
      launched = await launchUrl(
        Uri.parse(uri),
        mode: LaunchMode.externalApplication,
      );
    } on Exception {
      launched = false;
    }
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open that on this device.'),
        ),
      );
    }
  }
}

/// The Support & crisis help section: the crisis block first,
/// exactly as the Learn home's help card rendered it, followed by
/// the support groups. From Learn's home a crisis Call/Text action
/// is two taps away (section, then the action).
class SupportSectionScreen extends StatefulWidget {
  const SupportSectionScreen({super.key});

  @override
  State<SupportSectionScreen> createState() =>
      _SupportSectionScreenState();
}

class _SupportSectionScreenState extends State<SupportSectionScreen>
    with _UriLauncher<SupportSectionScreen> {
  Widget _helpCard(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.favorite_outline, size: 26),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    LearnContent.helpCardHeading,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(LearnContent.helpCardIntro),
            const Divider(height: 24),
            for (var i = 0; i < LearnContent.crisisResources.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              _crisisRow(context, LearnContent.crisisResources[i]),
            ],
            const SizedBox(height: 10),
            Text(
              'Tap a button to call or text. You can also tap and hold '
              'a contact to copy it. In an emergency, call your local '
              'emergency number.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _crisisRow(BuildContext context, CrisisResource resource) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(resource.name, style: theme.textTheme.titleSmall),
        const SizedBox(height: 2),
        SelectableText(
          resource.contact,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 2),
        Text(resource.note, style: theme.textTheme.bodySmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final action in resource.actions)
              FilledButton.tonalIcon(
                onPressed: () => _launchUri(action.uri),
                icon: Icon(
                  action.uri.startsWith('sms:')
                      ? Icons.sms_outlined
                      : Icons.call_outlined,
                  size: 18,
                ),
                label: Text(action.label),
              ),
          ],
        ),
      ],
    );
  }

  Widget _supportCard(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var g = 0; g < LearnContent.supportGroups.length; g++) ...[
              if (g > 0) const Divider(height: 24),
              Text(
                LearnContent.supportGroups[g].heading,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              for (final entry in LearnContent.supportGroups[g].entries) ...[
                InkWell(
                  onTap: () => _launchUri(entry.url),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                entry.name,
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(entry.detail),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Icon(Icons.open_in_new, size: 18),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _skyAppBar(context, 'Support & crisis help'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        children: [
          _helpCard(context),
          _supportCard(context),
        ],
      ),
    );
  }
}

/// The Books section: the book list; tapping a book expands it in
/// place to its full content — author, "Read this if…", blurb when
/// present, and the library action.
class BooksSectionScreen extends StatefulWidget {
  const BooksSectionScreen({super.key});

  @override
  State<BooksSectionScreen> createState() => _BooksSectionScreenState();
}

class _BooksSectionScreenState extends State<BooksSectionScreen>
    with _UriLauncher<BooksSectionScreen> {
  Widget _bookCard(BuildContext context, BookRecommendation book) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: ExpansionTile(
        leading: const Icon(Icons.menu_book_outlined, size: 26),
        title: Text(book.title, style: theme.textTheme.titleMedium),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(book.author, style: theme.textTheme.bodySmall),
          const SizedBox(height: 6),
          Text('Read this if… ${book.readThisIf}.'),
          if (book.blurb != null) ...[
            const SizedBox(height: 4),
            Text(book.blurb!),
          ],
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _launchUri(book.libraryUrl),
              icon: const Icon(Icons.local_library_outlined, size: 18),
              label: Text(book.libraryActionLabel),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _skyAppBar(context, 'Books'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        children: [
          for (final book in LearnContent.books) _bookCard(context, book),
        ],
      ),
    );
  }
}

/// The Glossary section: the search field lives here, at the top of
/// this section, with the category chips; terms stay grouped by
/// category and expand in place to definition and example.
class GlossarySectionScreen extends StatefulWidget {
  const GlossarySectionScreen({super.key});

  @override
  State<GlossarySectionScreen> createState() =>
      _GlossarySectionScreenState();
}

class _GlossarySectionScreenState extends State<GlossarySectionScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _category;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(GlossaryTerm term) {
    if (_category != null && term.category != _category) return false;
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return true;
    return term.term.toLowerCase().contains(query) ||
        term.definition.toLowerCase().contains(query) ||
        term.example.toLowerCase().contains(query);
  }

  Widget _glossary(BuildContext context) {
    final theme = Theme.of(context);
    final groups = <String, List<GlossaryTerm>>{};
    for (final term in LearnContent.glossary.where(_matches)) {
      groups.putIfAbsent(term.category, () => []).add(term);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('learn-glossary-search'),
          controller: _searchController,
          onChanged: (value) => setState(() => _query = value),
          decoration: InputDecoration(
            labelText: 'Look up any relationship term',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                  ),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('All terms'),
                selected: _category == null,
                onSelected: (_) => setState(() => _category = null),
              ),
              for (final category in LearnContent.glossaryCategories) ...[
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(category),
                  selected: _category == category,
                  onSelected: (selected) =>
                      setState(() => _category = selected ? category : null),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        if (groups.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'No terms match yet. Try a different word, or browse a '
              'category above.',
            ),
          )
        else
          for (final category in LearnContent.glossaryCategories)
            if (groups[category] != null) ...[
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 2),
                child: Text(category, style: theme.textTheme.titleMedium),
              ),
              for (final term in groups[category]!)
                ExpansionTile(
                  title: Text(term.term),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(term.definition),
                    const SizedBox(height: 8),
                    Text('Example: ${term.example}'),
                  ],
                ),
            ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _skyAppBar(context, 'Glossary'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        children: [
          _glossary(context),
        ],
      ),
    );
  }
}

/// The Learning paths section: the path list (title + promise);
/// tapping a path expands it in place so all of its micro-reads are
/// readable with no further tap.
class LearningPathsSectionScreen extends StatelessWidget {
  const LearningPathsSectionScreen({super.key});

  Widget _pathCard(BuildContext context, LearningPath path) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: ExpansionTile(
        leading: const Icon(Icons.route_outlined, size: 26),
        title: Text(path.title, style: theme.textTheme.titleMedium),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(path.promise),
          for (var i = 0; i < path.reads.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${i + 1}.'),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          path.reads[i].title,
                          style: theme.textTheme.titleSmall,
                        ),
                        const SizedBox(height: 2),
                        Text(path.reads[i].description),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: _skyAppBar(context, 'Learning paths'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        children: [
          for (final path in LearnContent.learningPaths)
            _pathCard(context, path),
        ],
      ),
    );
  }
}
