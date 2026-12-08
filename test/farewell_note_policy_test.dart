import 'package:flutter_test/flutter_test.dart';
import 'package:polycircle/services/farewell_note_policy.dart';

void main() {
  group('FarewellNotePolicy mirrors past_connection_fields.ts', () {
    test('clean notes are allowed and trimmed', () {
      expect(FarewellNotePolicy.refusalFor('Wishing you well.'), isNull);
      expect(
        FarewellNotePolicy.validate('  Take care.  '),
        'Take care.',
      );
    });

    test('blank notes are allowed (the note is optional)', () {
      expect(FarewellNotePolicy.refusalFor(''), isNull);
      expect(FarewellNotePolicy.refusalFor('   '), isNull);
      expect(FarewellNotePolicy.validate(''), '');
    });

    test('the founder case: "you suck" is refused with the server copy', () {
      expect(
        FarewellNotePolicy.refusalFor('you suck'),
        FarewellNotePolicy.refusalCopy,
      );
      expect(
        () => FarewellNotePolicy.validate('you suck'),
        throwsA(
          isA<FarewellNoteViolation>().having(
            (error) => error.userMessage,
            'userMessage',
            FarewellNotePolicy.refusalCopy,
          ),
        ),
      );
    });

    test('wordlist profanity is refused on word boundaries', () {
      for (final note in ['shit happens', 'You are an asshole', 'fuck off']) {
        expect(
          FarewellNotePolicy.refusalFor(note),
          FarewellNotePolicy.refusalCopy,
          reason: note,
        );
      }
    });

    test('Scunthorpe-class words pass', () {
      for (final note in [
        'I will miss this class',
        'pass on my regards',
        'I assume we wanted different things',
        'passing along my thanks',
      ]) {
        expect(FarewellNotePolicy.refusalFor(note), isNull, reason: note);
      }
    });

    test('abuse phrases are refused, including evasions', () {
      for (final note in [
        'you-suck',
        'y o u  s u c k',
        'screw u',
        'i hate u',
        "you're pathetic",
        'youre worthless',
        'go to hell',
      ]) {
        expect(
          FarewellNotePolicy.refusalFor(note),
          FarewellNotePolicy.refusalCopy,
          reason: note,
        );
      }
    });

    test('leetspeak and censored spellings are refused', () {
      for (final note in ['5hit', 'f*ck', 'fvck', 'h8 u']) {
        expect(
          FarewellNotePolicy.refusalFor(note),
          FarewellNotePolicy.refusalCopy,
          reason: note,
        );
      }
    });

    test('precomposed accented evasions are refused (NFKD parity)', () {
      for (final note in ['fück', 'shït', 'àsshole', 'bïtch']) {
        expect(
          FarewellNotePolicy.refusalFor(note),
          FarewellNotePolicy.refusalCopy,
          reason: note,
        );
      }
    });

    test('alternate leet fold and homoglyphs are refused', () {
      // 1 -> l in the alternate fold lands on the listed phrase.
      expect(
        FarewellNotePolicy.refusalFor("you're worth1ess"),
        FarewellNotePolicy.refusalCopy,
      );
      // Cyrillic small letter ES (U+0441) imitating Latin c.
      expect(
        FarewellNotePolicy.refusalFor('you su\u{441}k'),
        FarewellNotePolicy.refusalCopy,
      );
      // Fullwidth forms fold to ASCII before matching.
      expect(
        FarewellNotePolicy.refusalFor('\u{FF46}\u{FF55}\u{FF43}\u{FF4B}'),
        FarewellNotePolicy.refusalCopy,
      );
    });

    test('severe patterns refuse through UgcTextPolicy first', () {
      expect(
        FarewellNotePolicy.refusalFor('I will kill you'),
        FarewellNotePolicy.refusalCopy,
      );
      expect(
        FarewellNotePolicy.refusalFor('1 will k1ll you'),
        FarewellNotePolicy.refusalCopy,
      );
    });

    test('over 120 characters is refused with the too-long copy', () {
      final note = 'a' * (FarewellNotePolicy.maxLength + 1);
      expect(
        FarewellNotePolicy.refusalFor(note),
        FarewellNotePolicy.tooLongCopy,
      );
      expect(FarewellNotePolicy.refusalFor('a' * FarewellNotePolicy.maxLength),
          isNull);
    });

    test('generated NFKD table closes the exotic evasion classes', () {
      // Each of these is refused by the server (NFKD + \p{M} strip +
      // lowercase, then the confusable/leet folds) and must be refused
      // here too — the classes the delta-QA differential harness
      // caught: mathematical letters, enclosed letters, modifier
      // letters, ordinal indicators, dot-below letters, Roman
      // numerals, superscript digits, the micro sign, and combining
      // marks outside the Latin ranges.
      const refused = <String>[
        '\u{1D41F}\u{1D42E}\u{1D41C}\u{1D424}', // 𝐟𝐮𝐜𝐤 (math bold)
        '\u{1D5D9}\u{1D5E8}\u{1D5BC}\u{1D5C4}', // sans bold fuck
        'ⓕⓤⓒⓚ', // circled
        '🄵🅄🄲🄺', // squared capitals (U+1F130 block decomposes)
        'ᶠuck', // modifier letter f
        'bitcʰ', // modifier letter h
        'bastªrd', // feminine ordinal -> a
        'asshºle', // masculine ordinal -> o
        'Ḅitch', // B with dot below
        'fucǩ', // k with caron
        'ⅽock', // small Roman numeral c
        '⁵hit', // superscript five -> 5 -> s
        'cµnts', // micro sign -> mu -> u
        's\u064Fvck', // Arabic vowel mark inside a word
        'd\u05B0ick', // Hebrew point inside a word
        't\u093Cwat', // Devanagari nukta inside a word
        's\uFE0Fluts', // variation selector inside a word
        'fück', // precomposed u-umlaut (the TS comment's own case)
        'shït',
        'àsshole',
        // Letterlike symbols whose NFKD output mixes an ASCII letter
        // with a non-ASCII separator (the round-3 QA class).
        '℃ock', // DEGREE CELSIUS -> '°c' + 'ock'
        '℉uck', // DEGREE FAHRENHEIT -> '°f' + 'uck'
        '℀unt', // ACCOUNT OF -> 'a/c', leaving the token 'cunt'
      ];
      for (final note in refused) {
        expect(
          FarewellNotePolicy.refusalFor(note),
          FarewellNotePolicy.refusalCopy,
          reason: 'expected refusal for: $note',
        );
      }
    });

    test('letters NFKD does not decompose are NOT folded (server allows)', () {
      // ħ, ł, đ, ı, ð, þ, œ have no NFKD decomposition and are not in
      // the server's confusable map, so the server tokenizes around
      // them and allows these spellings; the client mirror must not
      // be stricter than the server here.
      const allowed = <String>[
        'słuts',
        'bitcħ',
        'đickhead',
        'bıtch',
        'bullshıt',
        'moðer',
        'œuvre',
        // Negative squared capitals (U+1F170 block) have no NFKD
        // decomposition either; the server allows this spelling.
        '🅵🆄🅲🅺',
      ];
      for (final note in allowed) {
        expect(
          FarewellNotePolicy.refusalFor(note),
          isNull,
          reason: 'expected allowance for: $note',
        );
      }
    });

    test('vocabulary constants carry the exact server values', () {
      expect(FarewellNotePolicy.maxLength, 120);
      expect(
        FarewellNotePolicy.refusalCopy,
        "That note can't be sent — it contains language that isn't allowed. "
        'You can reword it or end the connection without a note.',
      );
      expect(FarewellNotePolicy.profanityWords, hasLength(40));
      expect(FarewellNotePolicy.abusePhrases, hasLength(18));
      expect(FarewellNotePolicy.profanityWords, contains('fvck'));
      expect(FarewellNotePolicy.profanityWords, contains('svck'));
    });
  });
}
