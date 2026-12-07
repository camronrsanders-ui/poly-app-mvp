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

  // Precomposed accented letters (Latin-1 Supplement and the common
  // Latin Extended-A forms) folded to their base letters. This is the
  // piece of NFKD the matching needs: the TS module decomposes
  // precomposed forms (its own comment names "fück"), and a phone
  // keyboard produces the precomposed form, so without this table
  // "fück" / "shït" / "àsshole" would slip past the client while the
  // server refuses them.
  static const Map<String, String> _precomposedFold = <String, String>{
    'à': 'a',
    'á': 'a',
    'â': 'a',
    'ã': 'a',
    'ä': 'a',
    'å': 'a',
    'ā': 'a',
    'ă': 'a',
    'ą': 'a',
    'ǎ': 'a',
    'ȁ': 'a',
    'ȃ': 'a',
    'ç': 'c',
    'ć': 'c',
    'č': 'c',
    'ĉ': 'c',
    'ċ': 'c',
    'ď': 'd',
    'đ': 'd',
    'ð': 'd',
    'è': 'e',
    'é': 'e',
    'ê': 'e',
    'ë': 'e',
    'ē': 'e',
    'ĕ': 'e',
    'ė': 'e',
    'ę': 'e',
    'ě': 'e',
    'ȅ': 'e',
    'ȇ': 'e',
    'ĝ': 'g',
    'ğ': 'g',
    'ġ': 'g',
    'ģ': 'g',
    'ĥ': 'h',
    'ħ': 'h',
    'ì': 'i',
    'í': 'i',
    'î': 'i',
    'ï': 'i',
    'ĩ': 'i',
    'ī': 'i',
    'ĭ': 'i',
    'į': 'i',
    'ı': 'i',
    'ĵ': 'j',
    'ķ': 'k',
    'ĺ': 'l',
    'ļ': 'l',
    'ľ': 'l',
    'ŀ': 'l',
    'ł': 'l',
    'ñ': 'n',
    'ń': 'n',
    'ņ': 'n',
    'ň': 'n',
    'ò': 'o',
    'ó': 'o',
    'ô': 'o',
    'õ': 'o',
    'ö': 'o',
    'ō': 'o',
    'ŏ': 'o',
    'ő': 'o',
    'ǒ': 'o',
    'ȍ': 'o',
    'ȏ': 'o',
    'ŕ': 'r',
    'ŗ': 'r',
    'ř': 'r',
    'ś': 's',
    'ŝ': 's',
    'ş': 's',
    'š': 's',
    'ș': 's',
    'ţ': 't',
    'ť': 't',
    'ț': 't',
    'ù': 'u',
    'ú': 'u',
    'û': 'u',
    'ü': 'u',
    'ũ': 'u',
    'ū': 'u',
    'ŭ': 'u',
    'ů': 'u',
    'ű': 'u',
    'ų': 'u',
    'ǔ': 'u',
    'ȕ': 'u',
    'ȗ': 'u',
    'ý': 'y',
    'ÿ': 'y',
    'ŷ': 'y',
    'ź': 'z',
    'ż': 'z',
    'ž': 'z',
    'þ': 'th',
    'œ': 'oe',
    'ﬀ': 'ff',
    'ﬁ': 'fi',
    'ﬂ': 'fl',
    'ﬃ': 'ffi',
    'ﬄ': 'ffl',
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
      // Fullwidth forms (NFKD compatibility decomposition).
      var effective = rune;
      if (effective >= 0xFF01 && effective <= 0xFF5E) {
        effective -= 0xFEE0;
      } else if (effective == 0x3000) {
        effective = 0x20;
      }
      final lowered = String.fromCharCode(effective).toLowerCase();
      for (final lowerRune in lowered.runes) {
        // Combining marks (the Latin-relevant ranges of \p{M}) are
        // stripped, whether the input carried them separately or a
        // lowercase mapping produced one (İ -> i + combining dot).
        if ((lowerRune >= 0x0300 && lowerRune <= 0x036F) ||
            (lowerRune >= 0x1AB0 && lowerRune <= 0x1AFF) ||
            (lowerRune >= 0x1DC0 && lowerRune <= 0x1DFF) ||
            (lowerRune >= 0x20D0 && lowerRune <= 0x20FF) ||
            (lowerRune >= 0xFE20 && lowerRune <= 0xFE2F)) {
          continue;
        }
        var char = String.fromCharCode(lowerRune);
        // Circled letters (NFKD compatibility forms): ⓐ–ⓩ -> a–z.
        if (lowerRune >= 0x24D0 && lowerRune <= 0x24E9) {
          char = String.fromCharCode(0x61 + lowerRune - 0x24D0);
        }
        buffer.write(
          _precomposedFold[char] ??
              _confusableFold[char] ??
              leetFold[char] ??
              char,
        );
      }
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
