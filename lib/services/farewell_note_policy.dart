import 'ugc_text_policy.dart';

/// Thrown when a farewell note is refused by [FarewellNotePolicy].
/// Carries the exact server refusal copy.
class FarewellNoteViolation implements Exception {
  const FarewellNoteViolation(this.userMessage);

  final String userMessage;

  @override
  String toString() => userMessage;
}

/// Client mirror of the farewell-note validation in
/// functions/src/past_connection_fields.ts (PR 1, merged in #115).
///
/// The vocabulary below MUST match the TypeScript module word for word:
/// the profanity wordlist (including the conventional respellings
/// 'fvck' and 'svck'), the abuse-phrase list, the 120-character bound,
/// and the refusal copy are all pinned against the TS source by
/// tests/contracts/past_connections_client_contract.test.mjs.
///
/// Order of checks mirrors the server's normalizeFarewellNote:
/// UgcTextPolicy.ensureAllowed runs FIRST (the severe layer — direct
/// violent threats and minor-related sexual content), then this
/// note-scoped profanity/abuse layer. UgcTextPolicy itself is NOT
/// widened: profanity refusal applies to the farewell note only.
class FarewellNotePolicy {
  FarewellNotePolicy._();

  static const int maxLength = 120;

  static const String refusalCopy =
      "That note can't be sent — it contains language that isn't allowed. "
      'You can reword it or end the connection without a note.';

  static const String tooLongCopy =
      'Farewell note is too long (max 120 characters).';

  // Exact mirror of FAREWELL_NOTE_PROFANITY_WORDS in
  // past_connection_fields.ts, in the same order.
  static const List<String> profanityWords = <String>[
    'arsehole',
    'asshole',
    'assholes',
    'bastard',
    'bastards',
    'bitch',
    'bitches',
    'bitchy',
    'bollocks',
    'bullshit',
    'cock',
    'cocks',
    'cunt',
    'cunts',
    'damn',
    'dammit',
    'dick',
    'dicks',
    'dickhead',
    'fuck',
    'fucked',
    'fucker',
    'fuckers',
    'fucking',
    'fvck',
    'motherfucker',
    'motherfuckers',
    'piss',
    'pissed',
    'pussy',
    'shit',
    'shits',
    'shitty',
    'slut',
    'sluts',
    'svck',
    'twat',
    'wanker',
    'whore',
    'whores',
  ];

  // Exact mirror of FAREWELL_NOTE_ABUSE_PHRASES in
  // past_connection_fields.ts, in the same order.
  static const List<String> abusePhrases = <String>[
    'you suck',
    'you stink',
    "you're pathetic",
    'you are pathetic',
    "you're worthless",
    'you are worthless',
    "you're disgusting",
    'you are disgusting',
    "you're useless",
    'you are useless',
    "you're a loser",
    'you are a loser',
    'screw you',
    'fuck you',
    'fuck off',
    'go to hell',
    'hate you',
    'i hate you',
  ];

  static final Set<String> _profanitySet = profanityWords.toSet();

  static const Map<String, String> _leetFold = <String, String>{
    '0': 'o',
    '1': 'i',
    '3': 'e',
    '4': 'a',
    '5': 's',
    '7': 't',
    '@': 'a',
    r'$': 's',
    '!': 'i',
    '+': 't',
  };

  // '1' is ambiguous leet ('i' in "k1ll", 'l' in "worth1ess"); the
  // server matches against both folds and a refusal on either wins.
  static const Map<String, String> _leetFoldAlt = <String, String>{
    '0': 'o',
    '1': 'l',
    '3': 'e',
    '4': 'a',
    '5': 's',
    '7': 't',
    '@': 'a',
    r'$': 's',
    '!': 'i',
    '+': 't',
  };

  // Visual confusables folded onto the Latin letters they imitate —
  // the same map as CONFUSABLE_FOLD in the TS module.
  static const Map<String, String> _confusableFold = <String, String>{
    // Greek
    'α': 'a',
    'β': 'b',
    'ε': 'e',
    'η': 'n',
    'ι': 'i',
    'κ': 'k',
    'μ': 'u',
    'ν': 'v',
    'ο': 'o',
    'ρ': 'p',
    'σ': 'o',
    'ς': 'o',
    'τ': 't',
    'υ': 'u',
    'χ': 'x',
    'ω': 'w',
    // Cyrillic
    'а': 'a',
    'в': 'b',
    'с': 'c',
    'е': 'e',
    'һ': 'h',
    'і': 'i',
    'ј': 'j',
    'к': 'k',
    'м': 'm',
    'н': 'h',
    'о': 'o',
    'р': 'p',
    'ѕ': 's',
    'т': 't',
    'у': 'y',
    'х': 'x',
    // Latin lookalikes
    'ø': 'o',
    'æ': 'ae',
    'ß': 'ss',
  };

  /// Returns the user-facing refusal for [raw], or null when the note
  /// may be sent. An absent/blank note is always allowed (it is
  /// optional). Over-length returns [tooLongCopy]; refused content
  /// returns [refusalCopy] — the same copy the server carries.
  static String? refusalFor(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length > maxLength) return tooLongCopy;
    try {
      UgcTextPolicy.ensureAllowed(trimmed);
    } on UgcPolicyViolation {
      return refusalCopy;
    }
    final variants = <String>[
      _normalizeForMatching(trimmed, _leetFold),
      _normalizeForMatching(trimmed, _leetFoldAlt),
    ];
    for (final folded in variants) {
      // The server also runs the severe patterns against the folded
      // text, so a leet-encoded threat ("1 will k1ll you") is refused
      // even though the raw text does not match them.
      try {
        UgcTextPolicy.ensureAllowed(folded);
      } on UgcPolicyViolation {
        return refusalCopy;
      }
      if (_containsRefusedLanguage(folded)) return refusalCopy;
    }
    return null;
  }

  /// Returns the trimmed note ('' for an absent/blank note), throwing
  /// [FarewellNoteViolation] with the exact server copy when refused.
  static String validate(String raw) {
    final refusal = refusalFor(raw);
    if (refusal != null) throw FarewellNoteViolation(refusal);
    return raw.trim();
  }

  // Approximates the TS normalizeWithFold: NFKD decomposition is
  // reproduced for the surfaces that can hide this vocabulary —
  // fullwidth forms fold to ASCII, combining marks are stripped,
  // then lowercase + confusable/leet folding + whitespace collapse.
  static String _normalizeForMatching(
    String value,
    Map<String, String> leetFold,
  ) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      var char = String.fromCharCode(rune);
      // Fullwidth forms (NFKD compatibility decomposition).
      if (rune >= 0xFF01 && rune <= 0xFF5E) {
        char = String.fromCharCode(rune - 0xFEE0);
      } else if (rune == 0x3000) {
        char = ' ';
      }
      // Combining marks (the Latin-relevant ranges of \p{M}).
      if ((rune >= 0x0300 && rune <= 0x036F) ||
          (rune >= 0x1AB0 && rune <= 0x1AFF) ||
          (rune >= 0x1DC0 && rune <= 0x1DFF) ||
          (rune >= 0x20D0 && rune <= 0x20FF) ||
          (rune >= 0xFE20 && rune <= 0xFE2F)) {
        continue;
      }
      final lower = char.toLowerCase();
      buffer.write(_confusableFold[lower] ?? leetFold[lower] ?? lower);
    }
    return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static List<String> _tokensOf(String normalized) {
    return normalized
        .split(RegExp(r'[^a-z]+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
  }

  static RegExp _wildcardPattern(String vocab) {
    return RegExp(
      vocab.split('').map((char) => '(?:$char|\\*)').join(),
    );
  }

  // Port of farewellNoteContainsRefusedLanguage in the TS module.
  static bool _containsRefusedLanguage(String normalized) {
    final tokens = _tokensOf(normalized);
    for (final token in tokens) {
      if (_profanitySet.contains(token)) return true;
    }
    // "h8" standalone abuse token (see the TS module for rationale).
    final alnumTokens = normalized
        .split(RegExp(r'[^a-z0-9]+'))
        .where((token) => token.isNotEmpty);
    if (alnumTokens.any((token) => token == 'h8')) return true;

    final spaced = normalized.replaceAll(RegExp(r"['’]"), '');
    final spacedExpanded = spaced
        .replaceAll(RegExp(r'\bh8\b'), 'hate')
        .replaceAll(RegExp(r'\bu\b'), 'you');
    for (final phrase in abusePhrases) {
      final plainPhrase = phrase.replaceAll(RegExp(r"['’]"), '');
      if (spaced.contains(plainPhrase) ||
          spacedExpanded.contains(plainPhrase)) {
        return true;
      }
    }

    final squashed = tokens.join();
    final squashedExpanded =
        tokens.map((token) => token == 'u' ? 'you' : token).join();
    for (final phrase in abusePhrases) {
      final squashedPhrase =
          _tokensOf(phrase.replaceAll(RegExp(r"['’]"), '')).join();
      if (squashedPhrase.length >= 5 &&
          (squashed.contains(squashedPhrase) ||
              squashedExpanded.contains(squashedPhrase))) {
        return true;
      }
    }

    if (tokens.length > 1 && tokens.every((token) => token.length == 1)) {
      if (_profanitySet.contains(squashed)) return true;
    }

    if (normalized.contains('*')) {
      final cores = normalized
          .split(' ')
          .map((word) => word.replaceAll(RegExp(r'[^a-z*]'), ''))
          .where((core) => core.isNotEmpty)
          .map((core) => core == 'u' ? 'you' : core)
          .toList(growable: false);
      for (final core in cores) {
        if (core.contains('*')) {
          for (final word in profanityWords) {
            if (core.length == word.length &&
                _wildcardPattern(word).hasMatch(core)) {
              return true;
            }
          }
        }
      }
      final squashedStarred = cores.join();
      if (squashedStarred.contains('*')) {
        for (final word in profanityWords) {
          if (_wildcardPattern(word).hasMatch(squashedStarred)) return true;
        }
        for (final phrase in abusePhrases) {
          final squashedPhrase =
              _tokensOf(phrase.replaceAll(RegExp(r"['’]"), '')).join();
          if (squashedPhrase.length >= 5 &&
              _wildcardPattern(squashedPhrase).hasMatch(squashedStarred)) {
            return true;
          }
        }
      }
    }
    return false;
  }
}
