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

  // Generated NFKD fold table (5,227 entries, generated with
  // Node's Unicode 17.0 data — the same engine family the server
  // runs). The TS module runs
  // String.normalize('NFKD'), strips every \p{M} combining mark, and
  // lowercases before its confusable/leet folds; Dart has neither
  // NFKD nor Unicode property escapes, so that pipeline is baked
  // into this table instead: each entry maps one code point (hex)
  // to the string the TS pipeline produces for it ('' when the
  // character is a combining mark that the pipeline strips).
  // Values then pass through the same confusable/leet folds as the
  // TS module applies. Packed as hex=value pairs joined by '|',
  // with '%', '=' and '|' inside values percent-escaped. Regenerate
  // from the Unicode data whenever the TS module's normalization
  // changes; the differential parity harness in the PR description
  // is the check that this table still mirrors the server.
  static const String _nfkdFoldData =
      'a0= |a8= |aa=a|af= |b2=2|b3=3|b4= |b5=μ|b8= |b9=1|ba=o|bc=1⁄4|bd=1⁄2|be=3⁄4|c0=a|c1=a|c2=a|c3=a|c4=a'
      '|c5=a|c6=æ|c7=c|c8=e|c9=e|ca=e|cb=e|cc=i|cd=i|ce=i|cf=i|d1=n|d2=o|d3=o|d4=o|d5=o|d6=o|d8=ø|d9=u|da=u'
      '|db=u|dc=u|dd=y|e0=a|e1=a|e2=a|e3=a|e4=a|e5=a|e7=c|e8=e|e9=e|ea=e|eb=e|ec=i|ed=i|ee=i|ef=i|f1=n|f2=o'
      '|f3=o|f4=o|f5=o|f6=o|f9=u|fa=u|fb=u|fc=u|fd=y|ff=y|100=a|101=a|102=a|103=a|104=a|105=a|106=c|107=c|1'
      '08=c|109=c|10a=c|10b=c|10c=c|10d=c|10e=d|10f=d|112=e|113=e|114=e|115=e|116=e|117=e|118=e|119=e|11a=e'
      '|11b=e|11c=g|11d=g|11e=g|11f=g|120=g|121=g|122=g|123=g|124=h|125=h|128=i|129=i|12a=i|12b=i|12c=i|12d'
      '=i|12e=i|12f=i|130=i|132=ij|133=ij|134=j|135=j|136=k|137=k|139=l|13a=l|13b=l|13c=l|13d=l|13e=l|13f=l'
      '·|140=l·|143=n|144=n|145=n|146=n|147=n|148=n|149=ʼn|14c=o|14d=o|14e=o|14f=o|150=o|151=o|154=r|155=r|'
      '156=r|157=r|158=r|159=r|15a=s|15b=s|15c=s|15d=s|15e=s|15f=s|160=s|161=s|162=t|163=t|164=t|165=t|168='
      'u|169=u|16a=u|16b=u|16c=u|16d=u|16e=u|16f=u|170=u|171=u|172=u|173=u|174=w|175=w|176=y|177=y|178=y|17'
      '9=z|17a=z|17b=z|17c=z|17d=z|17e=z|17f=s|1a0=o|1a1=o|1af=u|1b0=u|1c4=dz|1c5=dz|1c6=dz|1c7=lj|1c8=lj|1'
      'c9=lj|1ca=nj|1cb=nj|1cc=nj|1cd=a|1ce=a|1cf=i|1d0=i|1d1=o|1d2=o|1d3=u|1d4=u|1d5=u|1d6=u|1d7=u|1d8=u|1'
      'd9=u|1da=u|1db=u|1dc=u|1de=a|1df=a|1e0=a|1e1=a|1e2=æ|1e3=æ|1e6=g|1e7=g|1e8=k|1e9=k|1ea=o|1eb=o|1ec=o'
      '|1ed=o|1f0=j|1f1=dz|1f2=dz|1f3=dz|1f4=g|1f5=g|1f8=n|1f9=n|1fa=a|1fb=a|1fc=æ|1fd=æ|1fe=ø|1ff=ø|200=a|'
      '201=a|202=a|203=a|204=e|205=e|206=e|207=e|208=i|209=i|20a=i|20b=i|20c=o|20d=o|20e=o|20f=o|210=r|211='
      'r|212=r|213=r|214=u|215=u|216=u|217=u|218=s|219=s|21a=t|21b=t|21e=h|21f=h|226=a|227=a|228=e|229=e|22'
      'a=o|22b=o|22c=o|22d=o|22e=o|22f=o|230=o|231=o|232=y|233=y|2b0=h|2b2=j|2b3=r|2b7=w|2b8=y|2d8= |2d9= |'
      '2da= |2db= |2dc= |2dd= |2e1=l|2e2=s|2e3=x|300=|301=|302=|303=|304=|305=|306=|307=|308=|309=|30a=|30b'
      '=|30c=|30d=|30e=|30f=|310=|311=|312=|313=|314=|315=|316=|317=|318=|319=|31a=|31b=|31c=|31d=|31e=|31f'
      '=|320=|321=|322=|323=|324=|325=|326=|327=|328=|329=|32a=|32b=|32c=|32d=|32e=|32f=|330=|331=|332=|333'
      '=|334=|335=|336=|337=|338=|339=|33a=|33b=|33c=|33d=|33e=|33f=|340=|341=|342=|343=|344=|345=|346=|347'
      '=|348=|349=|34a=|34b=|34c=|34d=|34e=|34f=|350=|351=|352=|353=|354=|355=|356=|357=|358=|359=|35a=|35b'
      '=|35c=|35d=|35e=|35f=|360=|361=|362=|363=|364=|365=|366=|367=|368=|369=|36a=|36b=|36c=|36d=|36e=|36f'
      '=|37a= |37e=;|384= |385= |386=α|388=ε|389=η|38a=ι|38c=ο|38e=υ|38f=ω|390=ι|391=α|392=β|395=ε|397=η|39'
      '9=ι|39a=κ|39c=μ|39d=ν|39f=ο|3a1=ρ|3a3=σ|3a4=τ|3a5=υ|3a7=χ|3a9=ω|3aa=ι|3ab=υ|3ac=α|3ad=ε|3ae=η|3af=ι|'
      '3b0=υ|3ca=ι|3cb=υ|3cc=ο|3cd=υ|3ce=ω|3d0=β|3d2=υ|3d3=υ|3d4=υ|3f0=κ|3f1=ρ|3f2=ς|3f5=ε|3f9=σ|400=е|401='
      'е|405=ѕ|406=і|407=і|408=ј|40c=к|40e=у|410=а|412=в|415=е|41a=к|41c=м|41d=н|41e=о|420=р|421=с|422=т|42'
      '3=у|425=х|450=е|451=е|457=і|45c=к|45e=у|483=|484=|485=|486=|487=|488=|489=|4ba=һ|4d0=а|4d1=а|4d2=а|4'
      'd3=а|4d6=е|4d7=е|4e6=о|4e7=о|4ee=у|4ef=у|4f0=у|4f1=у|4f2=у|4f3=у|591=|592=|593=|594=|595=|596=|597=|'
      '598=|599=|59a=|59b=|59c=|59d=|59e=|59f=|5a0=|5a1=|5a2=|5a3=|5a4=|5a5=|5a6=|5a7=|5a8=|5a9=|5aa=|5ab=|'
      '5ac=|5ad=|5ae=|5af=|5b0=|5b1=|5b2=|5b3=|5b4=|5b5=|5b6=|5b7=|5b8=|5b9=|5ba=|5bb=|5bc=|5bd=|5bf=|5c1=|'
      '5c2=|5c4=|5c5=|5c7=|610=|611=|612=|613=|614=|615=|616=|617=|618=|619=|61a=|64b=|64c=|64d=|64e=|64f=|'
      '650=|651=|652=|653=|654=|655=|656=|657=|658=|659=|65a=|65b=|65c=|65d=|65e=|65f=|670=|6d6=|6d7=|6d8=|'
      '6d9=|6da=|6db=|6dc=|6df=|6e0=|6e1=|6e2=|6e3=|6e4=|6e7=|6e8=|6ea=|6eb=|6ec=|6ed=|711=|730=|731=|732=|'
      '733=|734=|735=|736=|737=|738=|739=|73a=|73b=|73c=|73d=|73e=|73f=|740=|741=|742=|743=|744=|745=|746=|'
      '747=|748=|749=|74a=|7a6=|7a7=|7a8=|7a9=|7aa=|7ab=|7ac=|7ad=|7ae=|7af=|7b0=|7eb=|7ec=|7ed=|7ee=|7ef=|'
      '7f0=|7f1=|7f2=|7f3=|7fd=|816=|817=|818=|819=|81b=|81c=|81d=|81e=|81f=|820=|821=|822=|823=|825=|826=|'
      '827=|829=|82a=|82b=|82c=|82d=|859=|85a=|85b=|897=|898=|899=|89a=|89b=|89c=|89d=|89e=|89f=|8ca=|8cb=|'
      '8cc=|8cd=|8ce=|8cf=|8d0=|8d1=|8d2=|8d3=|8d4=|8d5=|8d6=|8d7=|8d8=|8d9=|8da=|8db=|8dc=|8dd=|8de=|8df=|'
      '8e0=|8e1=|8e3=|8e4=|8e5=|8e6=|8e7=|8e8=|8e9=|8ea=|8eb=|8ec=|8ed=|8ee=|8ef=|8f0=|8f1=|8f2=|8f3=|8f4=|'
      '8f5=|8f6=|8f7=|8f8=|8f9=|8fa=|8fb=|8fc=|8fd=|8fe=|8ff=|900=|901=|902=|903=|93a=|93b=|93c=|93e=|93f=|'
      '940=|941=|942=|943=|944=|945=|946=|947=|948=|949=|94a=|94b=|94c=|94d=|94e=|94f=|951=|952=|953=|954=|'
      '955=|956=|957=|962=|963=|981=|982=|983=|9bc=|9be=|9bf=|9c0=|9c1=|9c2=|9c3=|9c4=|9c7=|9c8=|9cb=|9cc=|'
      '9cd=|9d7=|9e2=|9e3=|9fe=|a01=|a02=|a03=|a3c=|a3e=|a3f=|a40=|a41=|a42=|a47=|a48=|a4b=|a4c=|a4d=|a51=|'
      'a70=|a71=|a75=|a81=|a82=|a83=|abc=|abe=|abf=|ac0=|ac1=|ac2=|ac3=|ac4=|ac5=|ac7=|ac8=|ac9=|acb=|acc=|'
      'acd=|ae2=|ae3=|afa=|afb=|afc=|afd=|afe=|aff=|b01=|b02=|b03=|b3c=|b3e=|b3f=|b40=|b41=|b42=|b43=|b44=|'
      'b47=|b48=|b4b=|b4c=|b4d=|b55=|b56=|b57=|b62=|b63=|b82=|bbe=|bbf=|bc0=|bc1=|bc2=|bc6=|bc7=|bc8=|bca=|'
      'bcb=|bcc=|bcd=|bd7=|c00=|c01=|c02=|c03=|c04=|c3c=|c3e=|c3f=|c40=|c41=|c42=|c43=|c44=|c46=|c47=|c48=|'
      'c4a=|c4b=|c4c=|c4d=|c55=|c56=|c62=|c63=|c81=|c82=|c83=|cbc=|cbe=|cbf=|cc0=|cc1=|cc2=|cc3=|cc4=|cc6=|'
      'cc7=|cc8=|cca=|ccb=|ccc=|ccd=|cd5=|cd6=|ce2=|ce3=|cf3=|d00=|d01=|d02=|d03=|d3b=|d3c=|d3e=|d3f=|d40=|'
      'd41=|d42=|d43=|d44=|d46=|d47=|d48=|d4a=|d4b=|d4c=|d4d=|d57=|d62=|d63=|d81=|d82=|d83=|dca=|dcf=|dd0=|'
      'dd1=|dd2=|dd3=|dd4=|dd6=|dd8=|dd9=|dda=|ddb=|ddc=|ddd=|dde=|ddf=|df2=|df3=|e31=|e34=|e35=|e36=|e37=|'
      'e38=|e39=|e3a=|e47=|e48=|e49=|e4a=|e4b=|e4c=|e4d=|e4e=|eb1=|eb4=|eb5=|eb6=|eb7=|eb8=|eb9=|eba=|ebb=|'
      'ebc=|ec8=|ec9=|eca=|ecb=|ecc=|ecd=|ece=|f18=|f19=|f35=|f37=|f39=|f3e=|f3f=|f71=|f72=|f73=|f74=|f75=|'
      'f76=|f77=|f78=|f79=|f7a=|f7b=|f7c=|f7d=|f7e=|f7f=|f80=|f81=|f82=|f83=|f84=|f86=|f87=|f8d=|f8e=|f8f=|'
      'f90=|f91=|f92=|f93=|f94=|f95=|f96=|f97=|f99=|f9a=|f9b=|f9c=|f9d=|f9e=|f9f=|fa0=|fa1=|fa2=|fa3=|fa4=|'
      'fa5=|fa6=|fa7=|fa8=|fa9=|faa=|fab=|fac=|fad=|fae=|faf=|fb0=|fb1=|fb2=|fb3=|fb4=|fb5=|fb6=|fb7=|fb8=|'
      'fb9=|fba=|fbb=|fbc=|fc6=|102b=|102c=|102d=|102e=|102f=|1030=|1031=|1032=|1033=|1034=|1035=|1036=|103'
      '7=|1038=|1039=|103a=|103b=|103c=|103d=|103e=|1056=|1057=|1058=|1059=|105e=|105f=|1060=|1062=|1063=|1'
      '064=|1067=|1068=|1069=|106a=|106b=|106c=|106d=|1071=|1072=|1073=|1074=|1082=|1083=|1084=|1085=|1086='
      '|1087=|1088=|1089=|108a=|108b=|108c=|108d=|108f=|109a=|109b=|109c=|109d=|135d=|135e=|135f=|1712=|171'
      '3=|1714=|1715=|1732=|1733=|1734=|1752=|1753=|1772=|1773=|17b4=|17b5=|17b6=|17b7=|17b8=|17b9=|17ba=|1'
      '7bb=|17bc=|17bd=|17be=|17bf=|17c0=|17c1=|17c2=|17c3=|17c4=|17c5=|17c6=|17c7=|17c8=|17c9=|17ca=|17cb='
      '|17cc=|17cd=|17ce=|17cf=|17d0=|17d1=|17d2=|17d3=|17dd=|180b=|180c=|180d=|180f=|1885=|1886=|18a9=|192'
      '0=|1921=|1922=|1923=|1924=|1925=|1926=|1927=|1928=|1929=|192a=|192b=|1930=|1931=|1932=|1933=|1934=|1'
      '935=|1936=|1937=|1938=|1939=|193a=|193b=|1a17=|1a18=|1a19=|1a1a=|1a1b=|1a55=|1a56=|1a57=|1a58=|1a59='
      '|1a5a=|1a5b=|1a5c=|1a5d=|1a5e=|1a60=|1a61=|1a62=|1a63=|1a64=|1a65=|1a66=|1a67=|1a68=|1a69=|1a6a=|1a6'
      'b=|1a6c=|1a6d=|1a6e=|1a6f=|1a70=|1a71=|1a72=|1a73=|1a74=|1a75=|1a76=|1a77=|1a78=|1a79=|1a7a=|1a7b=|1'
      'a7c=|1a7f=|1ab0=|1ab1=|1ab2=|1ab3=|1ab4=|1ab5=|1ab6=|1ab7=|1ab8=|1ab9=|1aba=|1abb=|1abc=|1abd=|1abe='
      '|1abf=|1ac0=|1ac1=|1ac2=|1ac3=|1ac4=|1ac5=|1ac6=|1ac7=|1ac8=|1ac9=|1aca=|1acb=|1acc=|1acd=|1ace=|1ac'
      'f=|1ad0=|1ad1=|1ad2=|1ad3=|1ad4=|1ad5=|1ad6=|1ad7=|1ad8=|1ad9=|1ada=|1adb=|1adc=|1add=|1ae0=|1ae1=|1'
      'ae2=|1ae3=|1ae4=|1ae5=|1ae6=|1ae7=|1ae8=|1ae9=|1aea=|1aeb=|1b00=|1b01=|1b02=|1b03=|1b04=|1b34=|1b35='
      '|1b36=|1b37=|1b38=|1b39=|1b3a=|1b3b=|1b3c=|1b3d=|1b3e=|1b3f=|1b40=|1b41=|1b42=|1b43=|1b44=|1b6b=|1b6'
      'c=|1b6d=|1b6e=|1b6f=|1b70=|1b71=|1b72=|1b73=|1b80=|1b81=|1b82=|1ba1=|1ba2=|1ba3=|1ba4=|1ba5=|1ba6=|1'
      'ba7=|1ba8=|1ba9=|1baa=|1bab=|1bac=|1bad=|1be6=|1be7=|1be8=|1be9=|1bea=|1beb=|1bec=|1bed=|1bee=|1bef='
      '|1bf0=|1bf1=|1bf2=|1bf3=|1c24=|1c25=|1c26=|1c27=|1c28=|1c29=|1c2a=|1c2b=|1c2c=|1c2d=|1c2e=|1c2f=|1c3'
      '0=|1c31=|1c32=|1c33=|1c34=|1c35=|1c36=|1c37=|1cd0=|1cd1=|1cd2=|1cd4=|1cd5=|1cd6=|1cd7=|1cd8=|1cd9=|1'
      'cda=|1cdb=|1cdc=|1cdd=|1cde=|1cdf=|1ce0=|1ce1=|1ce2=|1ce3=|1ce4=|1ce5=|1ce6=|1ce7=|1ce8=|1ced=|1cf4='
      '|1cf7=|1cf8=|1cf9=|1d2c=a|1d2d=æ|1d2e=b|1d30=d|1d31=e|1d33=g|1d34=h|1d35=i|1d36=j|1d37=k|1d38=l|1d39'
      '=m|1d3a=n|1d3c=o|1d3e=p|1d3f=r|1d40=t|1d41=u|1d42=w|1d43=a|1d47=b|1d48=d|1d49=e|1d4d=g|1d4f=k|1d50=m'
      '|1d52=o|1d56=p|1d57=t|1d58=u|1d5b=v|1d5d=β|1d61=χ|1d62=i|1d63=r|1d64=u|1d65=v|1d66=β|1d68=ρ|1d6a=χ|1'
      'd78=н|1d9c=c|1da0=f|1dbb=z|1dc0=|1dc1=|1dc2=|1dc3=|1dc4=|1dc5=|1dc6=|1dc7=|1dc8=|1dc9=|1dca=|1dcb=|1'
      'dcc=|1dcd=|1dce=|1dcf=|1dd0=|1dd1=|1dd2=|1dd3=|1dd4=|1dd5=|1dd6=|1dd7=|1dd8=|1dd9=|1dda=|1ddb=|1ddc='
      '|1ddd=|1dde=|1ddf=|1de0=|1de1=|1de2=|1de3=|1de4=|1de5=|1de6=|1de7=|1de8=|1de9=|1dea=|1deb=|1dec=|1de'
      'd=|1dee=|1def=|1df0=|1df1=|1df2=|1df3=|1df4=|1df5=|1df6=|1df7=|1df8=|1df9=|1dfa=|1dfb=|1dfc=|1dfd=|1'
      'dfe=|1dff=|1e00=a|1e01=a|1e02=b|1e03=b|1e04=b|1e05=b|1e06=b|1e07=b|1e08=c|1e09=c|1e0a=d|1e0b=d|1e0c='
      'd|1e0d=d|1e0e=d|1e0f=d|1e10=d|1e11=d|1e12=d|1e13=d|1e14=e|1e15=e|1e16=e|1e17=e|1e18=e|1e19=e|1e1a=e|'
      '1e1b=e|1e1c=e|1e1d=e|1e1e=f|1e1f=f|1e20=g|1e21=g|1e22=h|1e23=h|1e24=h|1e25=h|1e26=h|1e27=h|1e28=h|1e'
      '29=h|1e2a=h|1e2b=h|1e2c=i|1e2d=i|1e2e=i|1e2f=i|1e30=k|1e31=k|1e32=k|1e33=k|1e34=k|1e35=k|1e36=l|1e37'
      '=l|1e38=l|1e39=l|1e3a=l|1e3b=l|1e3c=l|1e3d=l|1e3e=m|1e3f=m|1e40=m|1e41=m|1e42=m|1e43=m|1e44=n|1e45=n'
      '|1e46=n|1e47=n|1e48=n|1e49=n|1e4a=n|1e4b=n|1e4c=o|1e4d=o|1e4e=o|1e4f=o|1e50=o|1e51=o|1e52=o|1e53=o|1'
      'e54=p|1e55=p|1e56=p|1e57=p|1e58=r|1e59=r|1e5a=r|1e5b=r|1e5c=r|1e5d=r|1e5e=r|1e5f=r|1e60=s|1e61=s|1e6'
      '2=s|1e63=s|1e64=s|1e65=s|1e66=s|1e67=s|1e68=s|1e69=s|1e6a=t|1e6b=t|1e6c=t|1e6d=t|1e6e=t|1e6f=t|1e70='
      't|1e71=t|1e72=u|1e73=u|1e74=u|1e75=u|1e76=u|1e77=u|1e78=u|1e79=u|1e7a=u|1e7b=u|1e7c=v|1e7d=v|1e7e=v|'
      '1e7f=v|1e80=w|1e81=w|1e82=w|1e83=w|1e84=w|1e85=w|1e86=w|1e87=w|1e88=w|1e89=w|1e8a=x|1e8b=x|1e8c=x|1e'
      '8d=x|1e8e=y|1e8f=y|1e90=z|1e91=z|1e92=z|1e93=z|1e94=z|1e95=z|1e96=h|1e97=t|1e98=w|1e99=y|1e9a=aʾ|1e9'
      'b=s|1e9e=ß|1ea0=a|1ea1=a|1ea2=a|1ea3=a|1ea4=a|1ea5=a|1ea6=a|1ea7=a|1ea8=a|1ea9=a|1eaa=a|1eab=a|1eac='
      'a|1ead=a|1eae=a|1eaf=a|1eb0=a|1eb1=a|1eb2=a|1eb3=a|1eb4=a|1eb5=a|1eb6=a|1eb7=a|1eb8=e|1eb9=e|1eba=e|'
      '1ebb=e|1ebc=e|1ebd=e|1ebe=e|1ebf=e|1ec0=e|1ec1=e|1ec2=e|1ec3=e|1ec4=e|1ec5=e|1ec6=e|1ec7=e|1ec8=i|1e'
      'c9=i|1eca=i|1ecb=i|1ecc=o|1ecd=o|1ece=o|1ecf=o|1ed0=o|1ed1=o|1ed2=o|1ed3=o|1ed4=o|1ed5=o|1ed6=o|1ed7'
      '=o|1ed8=o|1ed9=o|1eda=o|1edb=o|1edc=o|1edd=o|1ede=o|1edf=o|1ee0=o|1ee1=o|1ee2=o|1ee3=o|1ee4=u|1ee5=u'
      '|1ee6=u|1ee7=u|1ee8=u|1ee9=u|1eea=u|1eeb=u|1eec=u|1eed=u|1eee=u|1eef=u|1ef0=u|1ef1=u|1ef2=y|1ef3=y|1'
      'ef4=y|1ef5=y|1ef6=y|1ef7=y|1ef8=y|1ef9=y|1f00=α|1f01=α|1f02=α|1f03=α|1f04=α|1f05=α|1f06=α|1f07=α|1f0'
      '8=α|1f09=α|1f0a=α|1f0b=α|1f0c=α|1f0d=α|1f0e=α|1f0f=α|1f10=ε|1f11=ε|1f12=ε|1f13=ε|1f14=ε|1f15=ε|1f18='
      'ε|1f19=ε|1f1a=ε|1f1b=ε|1f1c=ε|1f1d=ε|1f20=η|1f21=η|1f22=η|1f23=η|1f24=η|1f25=η|1f26=η|1f27=η|1f28=η|'
      '1f29=η|1f2a=η|1f2b=η|1f2c=η|1f2d=η|1f2e=η|1f2f=η|1f30=ι|1f31=ι|1f32=ι|1f33=ι|1f34=ι|1f35=ι|1f36=ι|1f'
      '37=ι|1f38=ι|1f39=ι|1f3a=ι|1f3b=ι|1f3c=ι|1f3d=ι|1f3e=ι|1f3f=ι|1f40=ο|1f41=ο|1f42=ο|1f43=ο|1f44=ο|1f45'
      '=ο|1f48=ο|1f49=ο|1f4a=ο|1f4b=ο|1f4c=ο|1f4d=ο|1f50=υ|1f51=υ|1f52=υ|1f53=υ|1f54=υ|1f55=υ|1f56=υ|1f57=υ'
      '|1f59=υ|1f5b=υ|1f5d=υ|1f5f=υ|1f60=ω|1f61=ω|1f62=ω|1f63=ω|1f64=ω|1f65=ω|1f66=ω|1f67=ω|1f68=ω|1f69=ω|1'
      'f6a=ω|1f6b=ω|1f6c=ω|1f6d=ω|1f6e=ω|1f6f=ω|1f70=α|1f71=α|1f72=ε|1f73=ε|1f74=η|1f75=η|1f76=ι|1f77=ι|1f7'
      '8=ο|1f79=ο|1f7a=υ|1f7b=υ|1f7c=ω|1f7d=ω|1f80=α|1f81=α|1f82=α|1f83=α|1f84=α|1f85=α|1f86=α|1f87=α|1f88='
      'α|1f89=α|1f8a=α|1f8b=α|1f8c=α|1f8d=α|1f8e=α|1f8f=α|1f90=η|1f91=η|1f92=η|1f93=η|1f94=η|1f95=η|1f96=η|'
      '1f97=η|1f98=η|1f99=η|1f9a=η|1f9b=η|1f9c=η|1f9d=η|1f9e=η|1f9f=η|1fa0=ω|1fa1=ω|1fa2=ω|1fa3=ω|1fa4=ω|1f'
      'a5=ω|1fa6=ω|1fa7=ω|1fa8=ω|1fa9=ω|1faa=ω|1fab=ω|1fac=ω|1fad=ω|1fae=ω|1faf=ω|1fb0=α|1fb1=α|1fb2=α|1fb3'
      '=α|1fb4=α|1fb6=α|1fb7=α|1fb8=α|1fb9=α|1fba=α|1fbb=α|1fbc=α|1fbd= |1fbe=ι|1fbf= |1fc0= |1fc1= |1fc2=η'
      '|1fc3=η|1fc4=η|1fc6=η|1fc7=η|1fc8=ε|1fc9=ε|1fca=η|1fcb=η|1fcc=η|1fcd= |1fce= |1fcf= |1fd0=ι|1fd1=ι|1'
      'fd2=ι|1fd3=ι|1fd6=ι|1fd7=ι|1fd8=ι|1fd9=ι|1fda=ι|1fdb=ι|1fdd= |1fde= |1fdf= |1fe0=υ|1fe1=υ|1fe2=υ|1fe'
      '3=υ|1fe4=ρ|1fe5=ρ|1fe6=υ|1fe7=υ|1fe8=υ|1fe9=υ|1fea=υ|1feb=υ|1fec=ρ|1fed= |1fee= |1fef=`|1ff2=ω|1ff3='
      'ω|1ff4=ω|1ff6=ω|1ff7=ω|1ff8=ο|1ff9=ο|1ffa=ω|1ffb=ω|1ffc=ω|1ffd= |1ffe= |2000= |2001= |2002= |2003= |'
      '2004= |2005= |2006= |2007= |2008= |2009= |200a= |2017= |2024=.|2025=..|2026=...|202f= |203c=!!|203e='
      ' |2047=??|2048=?!|2049=!?|205f= |2070=0|2071=i|2074=4|2075=5|2076=6|2077=7|2078=8|2079=9|207a=+|207c'
      '=%3D|207d=(|207e=)|207f=n|2080=0|2081=1|2082=2|2083=3|2084=4|2085=5|2086=6|2087=7|2088=8|2089=9|208a'
      '=+|208c=%3D|208d=(|208e=)|2090=a|2091=e|2092=o|2093=x|2095=h|2096=k|2097=l|2098=m|2099=n|209a=p|209b'
      '=s|209c=t|20a8=rs|20d0=|20d1=|20d2=|20d3=|20d4=|20d5=|20d6=|20d7=|20d8=|20d9=|20da=|20db=|20dc=|20dd'
      '=|20de=|20df=|20e0=|20e1=|20e2=|20e3=|20e4=|20e5=|20e6=|20e7=|20e8=|20e9=|20ea=|20eb=|20ec=|20ed=|20'
      'ee=|20ef=|20f0=|2100=a/c|2101=a/s|2102=c|2103=°c|2105=c/o|2106=c/u|2109=°f|210a=g|210b=h|210c=h|210d'
      '=h|210e=h|2110=i|2111=i|2112=l|2113=l|2115=n|2116=no|2119=p|211a=q|211b=r|211c=r|211d=r|2120=sm|2121'
      '=tel|2122=tm|2124=z|2126=ω|2128=z|212a=k|212b=a|212c=b|212d=c|212f=e|2130=e|2131=f|2133=m|2134=o|213'
      '9=i|213b=fax|2145=d|2146=d|2147=e|2148=i|2149=j|2150=1⁄7|2151=1⁄9|2152=1⁄10|2153=1⁄3|2154=2⁄3|2155=1'
      '⁄5|2156=2⁄5|2157=3⁄5|2158=4⁄5|2159=1⁄6|215a=5⁄6|215b=1⁄8|215c=3⁄8|215d=5⁄8|215e=7⁄8|215f=1⁄|2160=i|2'
      '161=ii|2162=iii|2163=iv|2164=v|2165=vi|2166=vii|2167=viii|2168=ix|2169=x|216a=xi|216b=xii|216c=l|216'
      'd=c|216e=d|216f=m|2170=i|2171=ii|2172=iii|2173=iv|2174=v|2175=vi|2176=vii|2177=viii|2178=ix|2179=x|2'
      '17a=xi|217b=xii|217c=l|217d=c|217e=d|217f=m|2189=0⁄3|2260=%3D|226e=<|226f=>|2460=1|2461=2|2462=3|246'
      '3=4|2464=5|2465=6|2466=7|2467=8|2468=9|2469=10|246a=11|246b=12|246c=13|246d=14|246e=15|246f=16|2470='
      '17|2471=18|2472=19|2473=20|2474=(1)|2475=(2)|2476=(3)|2477=(4)|2478=(5)|2479=(6)|247a=(7)|247b=(8)|2'
      '47c=(9)|247d=(10)|247e=(11)|247f=(12)|2480=(13)|2481=(14)|2482=(15)|2483=(16)|2484=(17)|2485=(18)|24'
      '86=(19)|2487=(20)|2488=1.|2489=2.|248a=3.|248b=4.|248c=5.|248d=6.|248e=7.|248f=8.|2490=9.|2491=10.|2'
      '492=11.|2493=12.|2494=13.|2495=14.|2496=15.|2497=16.|2498=17.|2499=18.|249a=19.|249b=20.|249c=(a)|24'
      '9d=(b)|249e=(c)|249f=(d)|24a0=(e)|24a1=(f)|24a2=(g)|24a3=(h)|24a4=(i)|24a5=(j)|24a6=(k)|24a7=(l)|24a'
      '8=(m)|24a9=(n)|24aa=(o)|24ab=(p)|24ac=(q)|24ad=(r)|24ae=(s)|24af=(t)|24b0=(u)|24b1=(v)|24b2=(w)|24b3'
      '=(x)|24b4=(y)|24b5=(z)|24b6=a|24b7=b|24b8=c|24b9=d|24ba=e|24bb=f|24bc=g|24bd=h|24be=i|24bf=j|24c0=k|'
      '24c1=l|24c2=m|24c3=n|24c4=o|24c5=p|24c6=q|24c7=r|24c8=s|24c9=t|24ca=u|24cb=v|24cc=w|24cd=x|24ce=y|24'
      'cf=z|24d0=a|24d1=b|24d2=c|24d3=d|24d4=e|24d5=f|24d6=g|24d7=h|24d8=i|24d9=j|24da=k|24db=l|24dc=m|24dd'
      '=n|24de=o|24df=p|24e0=q|24e1=r|24e2=s|24e3=t|24e4=u|24e5=v|24e6=w|24e7=x|24e8=y|24e9=z|24ea=0|2a74=:'
      ':%3D|2a75=%3D%3D|2a76=%3D%3D%3D|2c7c=j|2c7d=v|2cef=|2cf0=|2cf1=|2d7f=|2de0=|2de1=|2de2=|2de3=|2de4=|'
      '2de5=|2de6=|2de7=|2de8=|2de9=|2dea=|2deb=|2dec=|2ded=|2dee=|2def=|2df0=|2df1=|2df2=|2df3=|2df4=|2df5'
      '=|2df6=|2df7=|2df8=|2df9=|2dfa=|2dfb=|2dfc=|2dfd=|2dfe=|2dff=|3000= |302a=|302b=|302c=|302d=|302e=|3'
      '02f=|3099=|309a=|309b= |309c= |3200=(ᄀ)|3201=(ᄂ)|3202=(ᄃ)|3203=(ᄅ)|3204=(ᄆ)|3205=(ᄇ)|3206=(ᄉ)|3207=('
      'ᄋ)|3208=(ᄌ)|3209=(ᄎ)|320a=(ᄏ)|320b=(ᄐ)|320c=(ᄑ)|320d=(ᄒ)|320e=(가)|320f=(나)|3210=(다)|3211=(라)|321'
      '2=(마)|3213=(바)|3214=(사)|3215=(아)|3216=(자)|3217=(차)|3218=(카)|3219=(타)|321a=(파)|321b=(하)|321'
      'c=(주)|321d=(오전)|321e=(오후)|3220=(一)|3221=(二)|3222=(三)|3223=(四)|3224=(五)|3225=(六)|3226=(七)|3227='
      '(八)|3228=(九)|3229=(十)|322a=(月)|322b=(火)|322c=(水)|322d=(木)|322e=(金)|322f=(土)|3230=(日)|3231=(株)|3232=('
      '有)|3233=(社)|3234=(名)|3235=(特)|3236=(財)|3237=(祝)|3238=(労)|3239=(代)|323a=(呼)|323b=(学)|323c=(監)|323d=(企'
      ')|323e=(資)|323f=(協)|3240=(祭)|3241=(休)|3242=(自)|3243=(至)|3250=pte|3251=21|3252=22|3253=23|3254=24|325'
      '5=25|3256=26|3257=27|3258=28|3259=29|325a=30|325b=31|325c=32|325d=33|325e=34|325f=35|32b1=36|32b2=37'
      '|32b3=38|32b4=39|32b5=40|32b6=41|32b7=42|32b8=43|32b9=44|32ba=45|32bb=46|32bc=47|32bd=48|32be=49|32b'
      'f=50|32c0=1月|32c1=2月|32c2=3月|32c3=4月|32c4=5月|32c5=6月|32c6=7月|32c7=8月|32c8=9月|32c9=10月|32ca=11月|32cb='
      '12月|32cc=hg|32cd=erg|32ce=ev|32cf=ltd|3358=0点|3359=1点|335a=2点|335b=3点|335c=4点|335d=5点|335e=6点|335f=7'
      '点|3360=8点|3361=9点|3362=10点|3363=11点|3364=12点|3365=13点|3366=14点|3367=15点|3368=16点|3369=17点|336a=18点|3'
      '36b=19点|336c=20点|336d=21点|336e=22点|336f=23点|3370=24点|3371=hpa|3372=da|3373=au|3374=bar|3375=ov|3376='
      'pc|3377=dm|3378=dm2|3379=dm3|337a=iu|3380=pa|3381=na|3382=μa|3383=ma|3384=ka|3385=kb|3386=mb|3387=gb'
      '|3388=cal|3389=kcal|338a=pf|338b=nf|338c=μf|338d=μg|338e=mg|338f=kg|3390=hz|3391=khz|3392=mhz|3393=g'
      'hz|3394=thz|3395=μl|3396=ml|3397=dl|3398=kl|3399=fm|339a=nm|339b=μm|339c=mm|339d=cm|339e=km|339f=mm2'
      '|33a0=cm2|33a1=m2|33a2=km2|33a3=mm3|33a4=cm3|33a5=m3|33a6=km3|33a7=m∕s|33a8=m∕s2|33a9=pa|33aa=kpa|33'
      'ab=mpa|33ac=gpa|33ad=rad|33ae=rad∕s|33af=rad∕s2|33b0=ps|33b1=ns|33b2=μs|33b3=ms|33b4=pv|33b5=nv|33b6'
      '=μv|33b7=mv|33b8=kv|33b9=mv|33ba=pw|33bb=nw|33bc=μw|33bd=mw|33be=kw|33bf=mw|33c0=kω|33c1=mω|33c2=a.m'
      '.|33c3=bq|33c4=cc|33c5=cd|33c6=c∕kg|33c7=co.|33c8=db|33c9=gy|33ca=ha|33cb=hp|33cc=in|33cd=kk|33ce=km'
      '|33cf=kt|33d0=lm|33d1=ln|33d2=log|33d3=lx|33d4=mb|33d5=mil|33d6=mol|33d7=ph|33d8=p.m.|33d9=ppm|33da='
      'pr|33db=sr|33dc=sv|33dd=wb|33de=v∕m|33df=a∕m|33e0=1日|33e1=2日|33e2=3日|33e3=4日|33e4=5日|33e5=6日|33e6=7日'
      '|33e7=8日|33e8=9日|33e9=10日|33ea=11日|33eb=12日|33ec=13日|33ed=14日|33ee=15日|33ef=16日|33f0=17日|33f1=18日|33'
      'f2=19日|33f3=20日|33f4=21日|33f5=22日|33f6=23日|33f7=24日|33f8=25日|33f9=26日|33fa=27日|33fb=28日|33fc=29日|33f'
      'd=30日|33fe=31日|33ff=gal|a66f=|a670=|a671=|a672=|a674=|a675=|a676=|a677=|a678=|a679=|a67a=|a67b=|a67c'
      '=|a67d=|a69e=|a69f=|a6f0=|a6f1=|a7f1=s|a7f2=c|a7f3=f|a7f4=q|a802=|a806=|a80b=|a823=|a824=|a825=|a826'
      '=|a827=|a82c=|a880=|a881=|a8b4=|a8b5=|a8b6=|a8b7=|a8b8=|a8b9=|a8ba=|a8bb=|a8bc=|a8bd=|a8be=|a8bf=|a8'
      'c0=|a8c1=|a8c2=|a8c3=|a8c4=|a8c5=|a8e0=|a8e1=|a8e2=|a8e3=|a8e4=|a8e5=|a8e6=|a8e7=|a8e8=|a8e9=|a8ea=|'
      'a8eb=|a8ec=|a8ed=|a8ee=|a8ef=|a8f0=|a8f1=|a8ff=|a926=|a927=|a928=|a929=|a92a=|a92b=|a92c=|a92d=|a947'
      '=|a948=|a949=|a94a=|a94b=|a94c=|a94d=|a94e=|a94f=|a950=|a951=|a952=|a953=|a980=|a981=|a982=|a983=|a9'
      'b3=|a9b4=|a9b5=|a9b6=|a9b7=|a9b8=|a9b9=|a9ba=|a9bb=|a9bc=|a9bd=|a9be=|a9bf=|a9c0=|a9e5=|aa29=|aa2a=|'
      'aa2b=|aa2c=|aa2d=|aa2e=|aa2f=|aa30=|aa31=|aa32=|aa33=|aa34=|aa35=|aa36=|aa43=|aa4c=|aa4d=|aa7b=|aa7c'
      '=|aa7d=|aab0=|aab2=|aab3=|aab4=|aab7=|aab8=|aabe=|aabf=|aac1=|aaeb=|aaec=|aaed=|aaee=|aaef=|aaf5=|aa'
      'f6=|abe3=|abe4=|abe5=|abe6=|abe7=|abe8=|abe9=|abea=|abec=|abed=|fb00=ff|fb01=fi|fb02=fl|fb03=ffi|fb0'
      '4=ffl|fb05=st|fb06=st|fb1e=|fb29=+|fc5e= |fc5f= |fc60= |fc61= |fc62= |fc63= |fdfa=صلى الله عليه وسلم'
      '|fdfb=جل جلاله|fe00=|fe01=|fe02=|fe03=|fe04=|fe05=|fe06=|fe07=|fe08=|fe09=|fe0a=|fe0b=|fe0c=|fe0d=|f'
      'e0e=|fe0f=|fe10=,|fe13=:|fe14=;|fe15=!|fe16=?|fe19=...|fe20=|fe21=|fe22=|fe23=|fe24=|fe25=|fe26=|fe2'
      '7=|fe28=|fe29=|fe2a=|fe2b=|fe2c=|fe2d=|fe2e=|fe2f=|fe30=..|fe33=_|fe34=_|fe35=(|fe36=)|fe37={|fe38=}'
      '|fe47=[|fe48=]|fe49= |fe4a= |fe4b= |fe4c= |fe4d=_|fe4e=_|fe4f=_|fe50=,|fe52=.|fe54=;|fe55=:|fe56=?|f'
      'e57=!|fe59=(|fe5a=)|fe5b={|fe5c=}|fe5f=#|fe60=&|fe61=*|fe62=+|fe63=-|fe64=<|fe65=>|fe66=%3D|fe68=\\|'
      'fe69=\$|fe6a=%25|fe6b=@|fe70= |fe72= |fe74= |fe76= |fe78= |fe7a= |fe7c= |fe7e= |ff01=!|ff02="|ff03=#'
      '|ff04=\$|ff05=%25|ff06=&|ff07=\'|ff08=(|ff09=)|ff0a=*|ff0b=+|ff0c=,|ff0d=-|ff0e=.|ff0f=/|ff10=0|ff11'
      '=1|ff12=2|ff13=3|ff14=4|ff15=5|ff16=6|ff17=7|ff18=8|ff19=9|ff1a=:|ff1b=;|ff1c=<|ff1d=%3D|ff1e=>|ff1f'
      '=?|ff20=@|ff21=a|ff22=b|ff23=c|ff24=d|ff25=e|ff26=f|ff27=g|ff28=h|ff29=i|ff2a=j|ff2b=k|ff2c=l|ff2d=m'
      '|ff2e=n|ff2f=o|ff30=p|ff31=q|ff32=r|ff33=s|ff34=t|ff35=u|ff36=v|ff37=w|ff38=x|ff39=y|ff3a=z|ff3b=[|f'
      'f3c=\\|ff3d=]|ff3e=^|ff3f=_|ff40=`|ff41=a|ff42=b|ff43=c|ff44=d|ff45=e|ff46=f|ff47=g|ff48=h|ff49=i|ff'
      '4a=j|ff4b=k|ff4c=l|ff4d=m|ff4e=n|ff4f=o|ff50=p|ff51=q|ff52=r|ff53=s|ff54=t|ff55=u|ff56=v|ff57=w|ff58'
      '=x|ff59=y|ff5a=z|ff5b={|ff5c=%7C|ff5d=}|ff5e=~|ff9e=|ff9f=|ffe3= |101fd=|102e0=|10376=|10377=|10378='
      '|10379=|1037a=|10783=æ|107a2=ø|107a5=q|10a01=|10a02=|10a03=|10a05=|10a06=|10a0c=|10a0d=|10a0e=|10a0f'
      '=|10a38=|10a39=|10a3a=|10a3f=|10ae5=|10ae6=|10d24=|10d25=|10d26=|10d27=|10d69=|10d6a=|10d6b=|10d6c=|'
      '10d6d=|10eab=|10eac=|10efa=|10efb=|10efc=|10efd=|10efe=|10eff=|10f46=|10f47=|10f48=|10f49=|10f4a=|10'
      'f4b=|10f4c=|10f4d=|10f4e=|10f4f=|10f50=|10f82=|10f83=|10f84=|10f85=|11000=|11001=|11002=|11038=|1103'
      '9=|1103a=|1103b=|1103c=|1103d=|1103e=|1103f=|11040=|11041=|11042=|11043=|11044=|11045=|11046=|11070='
      '|11073=|11074=|1107f=|11080=|11081=|11082=|110b0=|110b1=|110b2=|110b3=|110b4=|110b5=|110b6=|110b7=|1'
      '10b8=|110b9=|110ba=|110c2=|11100=|11101=|11102=|11127=|11128=|11129=|1112a=|1112b=|1112c=|1112d=|111'
      '2e=|1112f=|11130=|11131=|11132=|11133=|11134=|11145=|11146=|11173=|11180=|11181=|11182=|111b3=|111b4'
      '=|111b5=|111b6=|111b7=|111b8=|111b9=|111ba=|111bb=|111bc=|111bd=|111be=|111bf=|111c0=|111c9=|111ca=|'
      '111cb=|111cc=|111ce=|111cf=|1122c=|1122d=|1122e=|1122f=|11230=|11231=|11232=|11233=|11234=|11235=|11'
      '236=|11237=|1123e=|11241=|112df=|112e0=|112e1=|112e2=|112e3=|112e4=|112e5=|112e6=|112e7=|112e8=|112e'
      '9=|112ea=|11300=|11301=|11302=|11303=|1133b=|1133c=|1133e=|1133f=|11340=|11341=|11342=|11343=|11344='
      '|11347=|11348=|1134b=|1134c=|1134d=|11357=|11362=|11363=|11366=|11367=|11368=|11369=|1136a=|1136b=|1'
      '136c=|11370=|11371=|11372=|11373=|11374=|113b8=|113b9=|113ba=|113bb=|113bc=|113bd=|113be=|113bf=|113'
      'c0=|113c2=|113c5=|113c7=|113c8=|113c9=|113ca=|113cc=|113cd=|113ce=|113cf=|113d0=|113d2=|113e1=|113e2'
      '=|11435=|11436=|11437=|11438=|11439=|1143a=|1143b=|1143c=|1143d=|1143e=|1143f=|11440=|11441=|11442=|'
      '11443=|11444=|11445=|11446=|1145e=|114b0=|114b1=|114b2=|114b3=|114b4=|114b5=|114b6=|114b7=|114b8=|11'
      '4b9=|114ba=|114bb=|114bc=|114bd=|114be=|114bf=|114c0=|114c1=|114c2=|114c3=|115af=|115b0=|115b1=|115b'
      '2=|115b3=|115b4=|115b5=|115b8=|115b9=|115ba=|115bb=|115bc=|115bd=|115be=|115bf=|115c0=|115dc=|115dd='
      '|11630=|11631=|11632=|11633=|11634=|11635=|11636=|11637=|11638=|11639=|1163a=|1163b=|1163c=|1163d=|1'
      '163e=|1163f=|11640=|116ab=|116ac=|116ad=|116ae=|116af=|116b0=|116b1=|116b2=|116b3=|116b4=|116b5=|116'
      'b6=|116b7=|1171d=|1171e=|1171f=|11720=|11721=|11722=|11723=|11724=|11725=|11726=|11727=|11728=|11729'
      '=|1172a=|1172b=|1182c=|1182d=|1182e=|1182f=|11830=|11831=|11832=|11833=|11834=|11835=|11836=|11837=|'
      '11838=|11839=|1183a=|11930=|11931=|11932=|11933=|11934=|11935=|11937=|11938=|1193b=|1193c=|1193d=|11'
      '93e=|11940=|11942=|11943=|119d1=|119d2=|119d3=|119d4=|119d5=|119d6=|119d7=|119da=|119db=|119dc=|119d'
      'd=|119de=|119df=|119e0=|119e4=|11a01=|11a02=|11a03=|11a04=|11a05=|11a06=|11a07=|11a08=|11a09=|11a0a='
      '|11a33=|11a34=|11a35=|11a36=|11a37=|11a38=|11a39=|11a3b=|11a3c=|11a3d=|11a3e=|11a47=|11a51=|11a52=|1'
      '1a53=|11a54=|11a55=|11a56=|11a57=|11a58=|11a59=|11a5a=|11a5b=|11a8a=|11a8b=|11a8c=|11a8d=|11a8e=|11a'
      '8f=|11a90=|11a91=|11a92=|11a93=|11a94=|11a95=|11a96=|11a97=|11a98=|11a99=|11b60=|11b61=|11b62=|11b63'
      '=|11b64=|11b65=|11b66=|11b67=|11c2f=|11c30=|11c31=|11c32=|11c33=|11c34=|11c35=|11c36=|11c38=|11c39=|'
      '11c3a=|11c3b=|11c3c=|11c3d=|11c3e=|11c3f=|11c92=|11c93=|11c94=|11c95=|11c96=|11c97=|11c98=|11c99=|11'
      'c9a=|11c9b=|11c9c=|11c9d=|11c9e=|11c9f=|11ca0=|11ca1=|11ca2=|11ca3=|11ca4=|11ca5=|11ca6=|11ca7=|11ca'
      '9=|11caa=|11cab=|11cac=|11cad=|11cae=|11caf=|11cb0=|11cb1=|11cb2=|11cb3=|11cb4=|11cb5=|11cb6=|11d31='
      '|11d32=|11d33=|11d34=|11d35=|11d36=|11d3a=|11d3c=|11d3d=|11d3f=|11d40=|11d41=|11d42=|11d43=|11d44=|1'
      '1d45=|11d47=|11d8a=|11d8b=|11d8c=|11d8d=|11d8e=|11d90=|11d91=|11d93=|11d94=|11d95=|11d96=|11d97=|11e'
      'f3=|11ef4=|11ef5=|11ef6=|11f00=|11f01=|11f03=|11f34=|11f35=|11f36=|11f37=|11f38=|11f39=|11f3a=|11f3e'
      '=|11f3f=|11f40=|11f41=|11f42=|11f5a=|13440=|13447=|13448=|13449=|1344a=|1344b=|1344c=|1344d=|1344e=|'
      '1344f=|13450=|13451=|13452=|13453=|13454=|13455=|1611e=|1611f=|16120=|16121=|16122=|16123=|16124=|16'
      '125=|16126=|16127=|16128=|16129=|1612a=|1612b=|1612c=|1612d=|1612e=|1612f=|16af0=|16af1=|16af2=|16af'
      '3=|16af4=|16b30=|16b31=|16b32=|16b33=|16b34=|16b35=|16b36=|16f4f=|16f51=|16f52=|16f53=|16f54=|16f55='
      '|16f56=|16f57=|16f58=|16f59=|16f5a=|16f5b=|16f5c=|16f5d=|16f5e=|16f5f=|16f60=|16f61=|16f62=|16f63=|1'
      '6f64=|16f65=|16f66=|16f67=|16f68=|16f69=|16f6a=|16f6b=|16f6c=|16f6d=|16f6e=|16f6f=|16f70=|16f71=|16f'
      '72=|16f73=|16f74=|16f75=|16f76=|16f77=|16f78=|16f79=|16f7a=|16f7b=|16f7c=|16f7d=|16f7e=|16f7f=|16f80'
      '=|16f81=|16f82=|16f83=|16f84=|16f85=|16f86=|16f87=|16f8f=|16f90=|16f91=|16f92=|16fe4=|16ff0=|16ff1=|'
      '1bc9d=|1bc9e=|1ccd6=a|1ccd7=b|1ccd8=c|1ccd9=d|1ccda=e|1ccdb=f|1ccdc=g|1ccdd=h|1ccde=i|1ccdf=j|1cce0='
      'k|1cce1=l|1cce2=m|1cce3=n|1cce4=o|1cce5=p|1cce6=q|1cce7=r|1cce8=s|1cce9=t|1ccea=u|1cceb=v|1ccec=w|1c'
      'ced=x|1ccee=y|1ccef=z|1ccf0=0|1ccf1=1|1ccf2=2|1ccf3=3|1ccf4=4|1ccf5=5|1ccf6=6|1ccf7=7|1ccf8=8|1ccf9='
      '9|1cf00=|1cf01=|1cf02=|1cf03=|1cf04=|1cf05=|1cf06=|1cf07=|1cf08=|1cf09=|1cf0a=|1cf0b=|1cf0c=|1cf0d=|'
      '1cf0e=|1cf0f=|1cf10=|1cf11=|1cf12=|1cf13=|1cf14=|1cf15=|1cf16=|1cf17=|1cf18=|1cf19=|1cf1a=|1cf1b=|1c'
      'f1c=|1cf1d=|1cf1e=|1cf1f=|1cf20=|1cf21=|1cf22=|1cf23=|1cf24=|1cf25=|1cf26=|1cf27=|1cf28=|1cf29=|1cf2'
      'a=|1cf2b=|1cf2c=|1cf2d=|1cf30=|1cf31=|1cf32=|1cf33=|1cf34=|1cf35=|1cf36=|1cf37=|1cf38=|1cf39=|1cf3a='
      '|1cf3b=|1cf3c=|1cf3d=|1cf3e=|1cf3f=|1cf40=|1cf41=|1cf42=|1cf43=|1cf44=|1cf45=|1cf46=|1d165=|1d166=|1'
      'd167=|1d168=|1d169=|1d16d=|1d16e=|1d16f=|1d170=|1d171=|1d172=|1d17b=|1d17c=|1d17d=|1d17e=|1d17f=|1d1'
      '80=|1d181=|1d182=|1d185=|1d186=|1d187=|1d188=|1d189=|1d18a=|1d18b=|1d1aa=|1d1ab=|1d1ac=|1d1ad=|1d242'
      '=|1d243=|1d244=|1d400=a|1d401=b|1d402=c|1d403=d|1d404=e|1d405=f|1d406=g|1d407=h|1d408=i|1d409=j|1d40'
      'a=k|1d40b=l|1d40c=m|1d40d=n|1d40e=o|1d40f=p|1d410=q|1d411=r|1d412=s|1d413=t|1d414=u|1d415=v|1d416=w|'
      '1d417=x|1d418=y|1d419=z|1d41a=a|1d41b=b|1d41c=c|1d41d=d|1d41e=e|1d41f=f|1d420=g|1d421=h|1d422=i|1d42'
      '3=j|1d424=k|1d425=l|1d426=m|1d427=n|1d428=o|1d429=p|1d42a=q|1d42b=r|1d42c=s|1d42d=t|1d42e=u|1d42f=v|'
      '1d430=w|1d431=x|1d432=y|1d433=z|1d434=a|1d435=b|1d436=c|1d437=d|1d438=e|1d439=f|1d43a=g|1d43b=h|1d43'
      'c=i|1d43d=j|1d43e=k|1d43f=l|1d440=m|1d441=n|1d442=o|1d443=p|1d444=q|1d445=r|1d446=s|1d447=t|1d448=u|'
      '1d449=v|1d44a=w|1d44b=x|1d44c=y|1d44d=z|1d44e=a|1d44f=b|1d450=c|1d451=d|1d452=e|1d453=f|1d454=g|1d45'
      '6=i|1d457=j|1d458=k|1d459=l|1d45a=m|1d45b=n|1d45c=o|1d45d=p|1d45e=q|1d45f=r|1d460=s|1d461=t|1d462=u|'
      '1d463=v|1d464=w|1d465=x|1d466=y|1d467=z|1d468=a|1d469=b|1d46a=c|1d46b=d|1d46c=e|1d46d=f|1d46e=g|1d46'
      'f=h|1d470=i|1d471=j|1d472=k|1d473=l|1d474=m|1d475=n|1d476=o|1d477=p|1d478=q|1d479=r|1d47a=s|1d47b=t|'
      '1d47c=u|1d47d=v|1d47e=w|1d47f=x|1d480=y|1d481=z|1d482=a|1d483=b|1d484=c|1d485=d|1d486=e|1d487=f|1d48'
      '8=g|1d489=h|1d48a=i|1d48b=j|1d48c=k|1d48d=l|1d48e=m|1d48f=n|1d490=o|1d491=p|1d492=q|1d493=r|1d494=s|'
      '1d495=t|1d496=u|1d497=v|1d498=w|1d499=x|1d49a=y|1d49b=z|1d49c=a|1d49e=c|1d49f=d|1d4a2=g|1d4a5=j|1d4a'
      '6=k|1d4a9=n|1d4aa=o|1d4ab=p|1d4ac=q|1d4ae=s|1d4af=t|1d4b0=u|1d4b1=v|1d4b2=w|1d4b3=x|1d4b4=y|1d4b5=z|'
      '1d4b6=a|1d4b7=b|1d4b8=c|1d4b9=d|1d4bb=f|1d4bd=h|1d4be=i|1d4bf=j|1d4c0=k|1d4c1=l|1d4c2=m|1d4c3=n|1d4c'
      '5=p|1d4c6=q|1d4c7=r|1d4c8=s|1d4c9=t|1d4ca=u|1d4cb=v|1d4cc=w|1d4cd=x|1d4ce=y|1d4cf=z|1d4d0=a|1d4d1=b|'
      '1d4d2=c|1d4d3=d|1d4d4=e|1d4d5=f|1d4d6=g|1d4d7=h|1d4d8=i|1d4d9=j|1d4da=k|1d4db=l|1d4dc=m|1d4dd=n|1d4d'
      'e=o|1d4df=p|1d4e0=q|1d4e1=r|1d4e2=s|1d4e3=t|1d4e4=u|1d4e5=v|1d4e6=w|1d4e7=x|1d4e8=y|1d4e9=z|1d4ea=a|'
      '1d4eb=b|1d4ec=c|1d4ed=d|1d4ee=e|1d4ef=f|1d4f0=g|1d4f1=h|1d4f2=i|1d4f3=j|1d4f4=k|1d4f5=l|1d4f6=m|1d4f'
      '7=n|1d4f8=o|1d4f9=p|1d4fa=q|1d4fb=r|1d4fc=s|1d4fd=t|1d4fe=u|1d4ff=v|1d500=w|1d501=x|1d502=y|1d503=z|'
      '1d504=a|1d505=b|1d507=d|1d508=e|1d509=f|1d50a=g|1d50d=j|1d50e=k|1d50f=l|1d510=m|1d511=n|1d512=o|1d51'
      '3=p|1d514=q|1d516=s|1d517=t|1d518=u|1d519=v|1d51a=w|1d51b=x|1d51c=y|1d51e=a|1d51f=b|1d520=c|1d521=d|'
      '1d522=e|1d523=f|1d524=g|1d525=h|1d526=i|1d527=j|1d528=k|1d529=l|1d52a=m|1d52b=n|1d52c=o|1d52d=p|1d52'
      'e=q|1d52f=r|1d530=s|1d531=t|1d532=u|1d533=v|1d534=w|1d535=x|1d536=y|1d537=z|1d538=a|1d539=b|1d53b=d|'
      '1d53c=e|1d53d=f|1d53e=g|1d540=i|1d541=j|1d542=k|1d543=l|1d544=m|1d546=o|1d54a=s|1d54b=t|1d54c=u|1d54'
      'd=v|1d54e=w|1d54f=x|1d550=y|1d552=a|1d553=b|1d554=c|1d555=d|1d556=e|1d557=f|1d558=g|1d559=h|1d55a=i|'
      '1d55b=j|1d55c=k|1d55d=l|1d55e=m|1d55f=n|1d560=o|1d561=p|1d562=q|1d563=r|1d564=s|1d565=t|1d566=u|1d56'
      '7=v|1d568=w|1d569=x|1d56a=y|1d56b=z|1d56c=a|1d56d=b|1d56e=c|1d56f=d|1d570=e|1d571=f|1d572=g|1d573=h|'
      '1d574=i|1d575=j|1d576=k|1d577=l|1d578=m|1d579=n|1d57a=o|1d57b=p|1d57c=q|1d57d=r|1d57e=s|1d57f=t|1d58'
      '0=u|1d581=v|1d582=w|1d583=x|1d584=y|1d585=z|1d586=a|1d587=b|1d588=c|1d589=d|1d58a=e|1d58b=f|1d58c=g|'
      '1d58d=h|1d58e=i|1d58f=j|1d590=k|1d591=l|1d592=m|1d593=n|1d594=o|1d595=p|1d596=q|1d597=r|1d598=s|1d59'
      '9=t|1d59a=u|1d59b=v|1d59c=w|1d59d=x|1d59e=y|1d59f=z|1d5a0=a|1d5a1=b|1d5a2=c|1d5a3=d|1d5a4=e|1d5a5=f|'
      '1d5a6=g|1d5a7=h|1d5a8=i|1d5a9=j|1d5aa=k|1d5ab=l|1d5ac=m|1d5ad=n|1d5ae=o|1d5af=p|1d5b0=q|1d5b1=r|1d5b'
      '2=s|1d5b3=t|1d5b4=u|1d5b5=v|1d5b6=w|1d5b7=x|1d5b8=y|1d5b9=z|1d5ba=a|1d5bb=b|1d5bc=c|1d5bd=d|1d5be=e|'
      '1d5bf=f|1d5c0=g|1d5c1=h|1d5c2=i|1d5c3=j|1d5c4=k|1d5c5=l|1d5c6=m|1d5c7=n|1d5c8=o|1d5c9=p|1d5ca=q|1d5c'
      'b=r|1d5cc=s|1d5cd=t|1d5ce=u|1d5cf=v|1d5d0=w|1d5d1=x|1d5d2=y|1d5d3=z|1d5d4=a|1d5d5=b|1d5d6=c|1d5d7=d|'
      '1d5d8=e|1d5d9=f|1d5da=g|1d5db=h|1d5dc=i|1d5dd=j|1d5de=k|1d5df=l|1d5e0=m|1d5e1=n|1d5e2=o|1d5e3=p|1d5e'
      '4=q|1d5e5=r|1d5e6=s|1d5e7=t|1d5e8=u|1d5e9=v|1d5ea=w|1d5eb=x|1d5ec=y|1d5ed=z|1d5ee=a|1d5ef=b|1d5f0=c|'
      '1d5f1=d|1d5f2=e|1d5f3=f|1d5f4=g|1d5f5=h|1d5f6=i|1d5f7=j|1d5f8=k|1d5f9=l|1d5fa=m|1d5fb=n|1d5fc=o|1d5f'
      'd=p|1d5fe=q|1d5ff=r|1d600=s|1d601=t|1d602=u|1d603=v|1d604=w|1d605=x|1d606=y|1d607=z|1d608=a|1d609=b|'
      '1d60a=c|1d60b=d|1d60c=e|1d60d=f|1d60e=g|1d60f=h|1d610=i|1d611=j|1d612=k|1d613=l|1d614=m|1d615=n|1d61'
      '6=o|1d617=p|1d618=q|1d619=r|1d61a=s|1d61b=t|1d61c=u|1d61d=v|1d61e=w|1d61f=x|1d620=y|1d621=z|1d622=a|'
      '1d623=b|1d624=c|1d625=d|1d626=e|1d627=f|1d628=g|1d629=h|1d62a=i|1d62b=j|1d62c=k|1d62d=l|1d62e=m|1d62'
      'f=n|1d630=o|1d631=p|1d632=q|1d633=r|1d634=s|1d635=t|1d636=u|1d637=v|1d638=w|1d639=x|1d63a=y|1d63b=z|'
      '1d63c=a|1d63d=b|1d63e=c|1d63f=d|1d640=e|1d641=f|1d642=g|1d643=h|1d644=i|1d645=j|1d646=k|1d647=l|1d64'
      '8=m|1d649=n|1d64a=o|1d64b=p|1d64c=q|1d64d=r|1d64e=s|1d64f=t|1d650=u|1d651=v|1d652=w|1d653=x|1d654=y|'
      '1d655=z|1d656=a|1d657=b|1d658=c|1d659=d|1d65a=e|1d65b=f|1d65c=g|1d65d=h|1d65e=i|1d65f=j|1d660=k|1d66'
      '1=l|1d662=m|1d663=n|1d664=o|1d665=p|1d666=q|1d667=r|1d668=s|1d669=t|1d66a=u|1d66b=v|1d66c=w|1d66d=x|'
      '1d66e=y|1d66f=z|1d670=a|1d671=b|1d672=c|1d673=d|1d674=e|1d675=f|1d676=g|1d677=h|1d678=i|1d679=j|1d67'
      'a=k|1d67b=l|1d67c=m|1d67d=n|1d67e=o|1d67f=p|1d680=q|1d681=r|1d682=s|1d683=t|1d684=u|1d685=v|1d686=w|'
      '1d687=x|1d688=y|1d689=z|1d68a=a|1d68b=b|1d68c=c|1d68d=d|1d68e=e|1d68f=f|1d690=g|1d691=h|1d692=i|1d69'
      '3=j|1d694=k|1d695=l|1d696=m|1d697=n|1d698=o|1d699=p|1d69a=q|1d69b=r|1d69c=s|1d69d=t|1d69e=u|1d69f=v|'
      '1d6a0=w|1d6a1=x|1d6a2=y|1d6a3=z|1d6a8=α|1d6a9=β|1d6ac=ε|1d6ae=η|1d6b0=ι|1d6b1=κ|1d6b3=μ|1d6b4=ν|1d6b'
      '6=ο|1d6b8=ρ|1d6ba=σ|1d6bb=τ|1d6bc=υ|1d6be=χ|1d6c0=ω|1d6c2=α|1d6c3=β|1d6c6=ε|1d6c8=η|1d6ca=ι|1d6cb=κ|'
      '1d6cd=μ|1d6ce=ν|1d6d0=ο|1d6d2=ρ|1d6d3=ς|1d6d4=σ|1d6d5=τ|1d6d6=υ|1d6d8=χ|1d6da=ω|1d6dc=ε|1d6de=κ|1d6e'
      '0=ρ|1d6e2=α|1d6e3=β|1d6e6=ε|1d6e8=η|1d6ea=ι|1d6eb=κ|1d6ed=μ|1d6ee=ν|1d6f0=ο|1d6f2=ρ|1d6f4=σ|1d6f5=τ|'
      '1d6f6=υ|1d6f8=χ|1d6fa=ω|1d6fc=α|1d6fd=β|1d700=ε|1d702=η|1d704=ι|1d705=κ|1d707=μ|1d708=ν|1d70a=ο|1d70'
      'c=ρ|1d70d=ς|1d70e=σ|1d70f=τ|1d710=υ|1d712=χ|1d714=ω|1d716=ε|1d718=κ|1d71a=ρ|1d71c=α|1d71d=β|1d720=ε|'
      '1d722=η|1d724=ι|1d725=κ|1d727=μ|1d728=ν|1d72a=ο|1d72c=ρ|1d72e=σ|1d72f=τ|1d730=υ|1d732=χ|1d734=ω|1d73'
      '6=α|1d737=β|1d73a=ε|1d73c=η|1d73e=ι|1d73f=κ|1d741=μ|1d742=ν|1d744=ο|1d746=ρ|1d747=ς|1d748=σ|1d749=τ|'
      '1d74a=υ|1d74c=χ|1d74e=ω|1d750=ε|1d752=κ|1d754=ρ|1d756=α|1d757=β|1d75a=ε|1d75c=η|1d75e=ι|1d75f=κ|1d76'
      '1=μ|1d762=ν|1d764=ο|1d766=ρ|1d768=σ|1d769=τ|1d76a=υ|1d76c=χ|1d76e=ω|1d770=α|1d771=β|1d774=ε|1d776=η|'
      '1d778=ι|1d779=κ|1d77b=μ|1d77c=ν|1d77e=ο|1d780=ρ|1d781=ς|1d782=σ|1d783=τ|1d784=υ|1d786=χ|1d788=ω|1d78'
      'a=ε|1d78c=κ|1d78e=ρ|1d790=α|1d791=β|1d794=ε|1d796=η|1d798=ι|1d799=κ|1d79b=μ|1d79c=ν|1d79e=ο|1d7a0=ρ|'
      '1d7a2=σ|1d7a3=τ|1d7a4=υ|1d7a6=χ|1d7a8=ω|1d7aa=α|1d7ab=β|1d7ae=ε|1d7b0=η|1d7b2=ι|1d7b3=κ|1d7b5=μ|1d7b'
      '6=ν|1d7b8=ο|1d7ba=ρ|1d7bb=ς|1d7bc=σ|1d7bd=τ|1d7be=υ|1d7c0=χ|1d7c2=ω|1d7c4=ε|1d7c6=κ|1d7c8=ρ|1d7ce=0|'
      '1d7cf=1|1d7d0=2|1d7d1=3|1d7d2=4|1d7d3=5|1d7d4=6|1d7d5=7|1d7d6=8|1d7d7=9|1d7d8=0|1d7d9=1|1d7da=2|1d7d'
      'b=3|1d7dc=4|1d7dd=5|1d7de=6|1d7df=7|1d7e0=8|1d7e1=9|1d7e2=0|1d7e3=1|1d7e4=2|1d7e5=3|1d7e6=4|1d7e7=5|'
      '1d7e8=6|1d7e9=7|1d7ea=8|1d7eb=9|1d7ec=0|1d7ed=1|1d7ee=2|1d7ef=3|1d7f0=4|1d7f1=5|1d7f2=6|1d7f3=7|1d7f'
      '4=8|1d7f5=9|1d7f6=0|1d7f7=1|1d7f8=2|1d7f9=3|1d7fa=4|1d7fb=5|1d7fc=6|1d7fd=7|1d7fe=8|1d7ff=9|1da00=|1'
      'da01=|1da02=|1da03=|1da04=|1da05=|1da06=|1da07=|1da08=|1da09=|1da0a=|1da0b=|1da0c=|1da0d=|1da0e=|1da'
      '0f=|1da10=|1da11=|1da12=|1da13=|1da14=|1da15=|1da16=|1da17=|1da18=|1da19=|1da1a=|1da1b=|1da1c=|1da1d'
      '=|1da1e=|1da1f=|1da20=|1da21=|1da22=|1da23=|1da24=|1da25=|1da26=|1da27=|1da28=|1da29=|1da2a=|1da2b=|'
      '1da2c=|1da2d=|1da2e=|1da2f=|1da30=|1da31=|1da32=|1da33=|1da34=|1da35=|1da36=|1da3b=|1da3c=|1da3d=|1d'
      'a3e=|1da3f=|1da40=|1da41=|1da42=|1da43=|1da44=|1da45=|1da46=|1da47=|1da48=|1da49=|1da4a=|1da4b=|1da4'
      'c=|1da4d=|1da4e=|1da4f=|1da50=|1da51=|1da52=|1da53=|1da54=|1da55=|1da56=|1da57=|1da58=|1da59=|1da5a='
      '|1da5b=|1da5c=|1da5d=|1da5e=|1da5f=|1da60=|1da61=|1da62=|1da63=|1da64=|1da65=|1da66=|1da67=|1da68=|1'
      'da69=|1da6a=|1da6b=|1da6c=|1da75=|1da84=|1da9b=|1da9c=|1da9d=|1da9e=|1da9f=|1daa1=|1daa2=|1daa3=|1da'
      'a4=|1daa5=|1daa6=|1daa7=|1daa8=|1daa9=|1daaa=|1daab=|1daac=|1daad=|1daae=|1daaf=|1e000=|1e001=|1e002'
      '=|1e003=|1e004=|1e005=|1e006=|1e008=|1e009=|1e00a=|1e00b=|1e00c=|1e00d=|1e00e=|1e00f=|1e010=|1e011=|'
      '1e012=|1e013=|1e014=|1e015=|1e016=|1e017=|1e018=|1e01b=|1e01c=|1e01d=|1e01e=|1e01f=|1e020=|1e021=|1e'
      '023=|1e024=|1e026=|1e027=|1e028=|1e029=|1e02a=|1e030=а|1e032=в|1e035=е|1e039=к|1e03b=м|1e03c=о|1e03e'
      '=р|1e03f=с|1e040=т|1e041=у|1e043=х|1e04c=і|1e04d=ј|1e051=а|1e053=в|1e056=е|1e05a=к|1e05c=о|1e05e=с|1'
      'e05f=у|1e061=х|1e068=і|1e069=ѕ|1e08f=|1e130=|1e131=|1e132=|1e133=|1e134=|1e135=|1e136=|1e2ae=|1e2ec='
      '|1e2ed=|1e2ee=|1e2ef=|1e4ec=|1e4ed=|1e4ee=|1e4ef=|1e5ee=|1e5ef=|1e6e3=|1e6e6=|1e6ee=|1e6ef=|1e6f5=|1'
      'e8d0=|1e8d1=|1e8d2=|1e8d3=|1e8d4=|1e8d5=|1e8d6=|1e944=|1e945=|1e946=|1e947=|1e948=|1e949=|1e94a=|1f1'
      '00=0.|1f101=0,|1f102=1,|1f103=2,|1f104=3,|1f105=4,|1f106=5,|1f107=6,|1f108=7,|1f109=8,|1f10a=9,|1f11'
      '0=(a)|1f111=(b)|1f112=(c)|1f113=(d)|1f114=(e)|1f115=(f)|1f116=(g)|1f117=(h)|1f118=(i)|1f119=(j)|1f11'
      'a=(k)|1f11b=(l)|1f11c=(m)|1f11d=(n)|1f11e=(o)|1f11f=(p)|1f120=(q)|1f121=(r)|1f122=(s)|1f123=(t)|1f12'
      '4=(u)|1f125=(v)|1f126=(w)|1f127=(x)|1f128=(y)|1f129=(z)|1f12a=〔s〕|1f12b=c|1f12c=r|1f12d=cd|1f12e=wz|'
      '1f130=a|1f131=b|1f132=c|1f133=d|1f134=e|1f135=f|1f136=g|1f137=h|1f138=i|1f139=j|1f13a=k|1f13b=l|1f13'
      'c=m|1f13d=n|1f13e=o|1f13f=p|1f140=q|1f141=r|1f142=s|1f143=t|1f144=u|1f145=v|1f146=w|1f147=x|1f148=y|'
      '1f149=z|1f14a=hv|1f14b=mv|1f14c=sd|1f14d=ss|1f14e=ppv|1f14f=wc|1f16a=mc|1f16b=md|1f16c=mr|1f190=dj|1'
      'fbf0=0|1fbf1=1|1fbf2=2|1fbf3=3|1fbf4=4|1fbf5=5|1fbf6=6|1fbf7=7|1fbf8=8|1fbf9=9|e0100=|e0101=|e0102=|'
      'e0103=|e0104=|e0105=|e0106=|e0107=|e0108=|e0109=|e010a=|e010b=|e010c=|e010d=|e010e=|e010f=|e0110=|e0'
      '111=|e0112=|e0113=|e0114=|e0115=|e0116=|e0117=|e0118=|e0119=|e011a=|e011b=|e011c=|e011d=|e011e=|e011'
      'f=|e0120=|e0121=|e0122=|e0123=|e0124=|e0125=|e0126=|e0127=|e0128=|e0129=|e012a=|e012b=|e012c=|e012d='
      '|e012e=|e012f=|e0130=|e0131=|e0132=|e0133=|e0134=|e0135=|e0136=|e0137=|e0138=|e0139=|e013a=|e013b=|e'
      '013c=|e013d=|e013e=|e013f=|e0140=|e0141=|e0142=|e0143=|e0144=|e0145=|e0146=|e0147=|e0148=|e0149=|e01'
      '4a=|e014b=|e014c=|e014d=|e014e=|e014f=|e0150=|e0151=|e0152=|e0153=|e0154=|e0155=|e0156=|e0157=|e0158'
      '=|e0159=|e015a=|e015b=|e015c=|e015d=|e015e=|e015f=|e0160=|e0161=|e0162=|e0163=|e0164=|e0165=|e0166=|'
      'e0167=|e0168=|e0169=|e016a=|e016b=|e016c=|e016d=|e016e=|e016f=|e0170=|e0171=|e0172=|e0173=|e0174=|e0'
      '175=|e0176=|e0177=|e0178=|e0179=|e017a=|e017b=|e017c=|e017d=|e017e=|e017f=|e0180=|e0181=|e0182=|e018'
      '3=|e0184=|e0185=|e0186=|e0187=|e0188=|e0189=|e018a=|e018b=|e018c=|e018d=|e018e=|e018f=|e0190=|e0191='
      '|e0192=|e0193=|e0194=|e0195=|e0196=|e0197=|e0198=|e0199=|e019a=|e019b=|e019c=|e019d=|e019e=|e019f=|e'
      '01a0=|e01a1=|e01a2=|e01a3=|e01a4=|e01a5=|e01a6=|e01a7=|e01a8=|e01a9=|e01aa=|e01ab=|e01ac=|e01ad=|e01'
      'ae=|e01af=|e01b0=|e01b1=|e01b2=|e01b3=|e01b4=|e01b5=|e01b6=|e01b7=|e01b8=|e01b9=|e01ba=|e01bb=|e01bc'
      '=|e01bd=|e01be=|e01bf=|e01c0=|e01c1=|e01c2=|e01c3=|e01c4=|e01c5=|e01c6=|e01c7=|e01c8=|e01c9=|e01ca=|'
      'e01cb=|e01cc=|e01cd=|e01ce=|e01cf=|e01d0=|e01d1=|e01d2=|e01d3=|e01d4=|e01d5=|e01d6=|e01d7=|e01d8=|e0'
      '1d9=|e01da=|e01db=|e01dc=|e01dd=|e01de=|e01df=|e01e0=|e01e1=|e01e2=|e01e3=|e01e4=|e01e5=|e01e6=|e01e'
      '7=|e01e8=|e01e9=|e01ea=|e01eb=|e01ec=|e01ed=|e01ee=|e01ef=';

  static final Map<String, String> _nfkdFold = _parseNfkdFold();

  static Map<String, String> _parseNfkdFold() {
    final map = <String, String>{};
    for (final entry in _nfkdFoldData.split('|')) {
      final eq = entry.indexOf('=');
      final codePoint = int.parse(entry.substring(0, eq), radix: 16);
      final value = entry
          .substring(eq + 1)
          .replaceAll('%7C', '|')
          .replaceAll('%3D', '=')
          .replaceAll('%25', '%');
      map[String.fromCharCode(codePoint)] = value;
    }
    return map;
  }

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

  // Mirrors the TS normalizeWithFold: the generated table above
  // reproduces its NFKD + mark-strip + lowercase steps per code
  // point; the confusable and leet folds then apply per resulting
  // character, exactly as in the TS loop. Whitespace collapses the
  // same way.
  static String _normalizeForMatching(
    String value,
    Map<String, String> leetFold,
  ) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final char = String.fromCharCode(rune);
      final decomposed = _nfkdFold[char];
      if (decomposed != null) {
        for (final innerRune in decomposed.runes) {
          final inner = String.fromCharCode(innerRune);
          buffer.write(_confusableFold[inner] ?? leetFold[inner] ?? inner);
        }
        continue;
      }
      final lowered = char.toLowerCase();
      for (final lowerRune in lowered.runes) {
        final inner = String.fromCharCode(lowerRune);
        buffer.write(_confusableFold[inner] ?? leetFold[inner] ?? inner);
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
