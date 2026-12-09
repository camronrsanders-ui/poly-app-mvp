import 'package:flutter/material.dart';

import '../../services/past_connections_service.dart';
import '../../services/profile_media_service.dart';

typedef PastConnectionsLoader = Future<Map<String, dynamic>> Function();

typedef PastConnectionsUidAction = Future<void> Function(String uid);

typedef PastConnectionsRespondAction = Future<void> Function(
  String uid,
  bool accept,
);

typedef PastConnectionsPhotoLoader = Future<List<VisibleProfilePhoto>> Function(
    String uid);

/// One row of the Passed group, parsed from the `listMyPastConnections`
/// callable payload (functions/src/past_connections.ts).
class PassedConnection {
  const PassedConnection({
    required this.uid,
    required this.displayName,
    required this.passedAtMs,
  });

  final String uid;
  final String displayName;
  final int passedAtMs;

  DateTime? get passedAt =>
      passedAtMs > 0 ? DateTime.fromMillisecondsSinceEpoch(passedAtMs) : null;
}

/// The farewell note on an ended connection, as the callable shapes it:
/// `mine` is true when the signed-in member left the note.
class EndedConnectionNote {
  const EndedConnectionNote({
    required this.text,
    required this.fromUid,
    required this.mine,
  });

  final String text;
  final String fromUid;
  final bool mine;
}

/// One row of the Ended group. [requestState] carries the backend's
/// exact vocabulary: none, pending_outgoing, pending_incoming,
/// declined_cooldown, route_closed (a row the viewer forgot is never
/// returned by the callable at all).
class EndedConnection {
  const EndedConnection({
    required this.uid,
    required this.displayName,
    required this.endedAtMs,
    required this.endedByMe,
    required this.note,
    required this.requestState,
    required this.cooldownUntilMs,
    required this.canRequest,
  });

  final String uid;
  final String displayName;
  final int endedAtMs;
  final bool endedByMe;
  final EndedConnectionNote? note;
  final String requestState;
  final int? cooldownUntilMs;
  final bool canRequest;

  DateTime? get endedAt =>
      endedAtMs > 0 ? DateTime.fromMillisecondsSinceEpoch(endedAtMs) : null;

  DateTime? get cooldownUntil => cooldownUntilMs != null
      ? DateTime.fromMillisecondsSinceEpoch(cooldownUntilMs!)
      : null;
}

/// Parsed `listMyPastConnections` payload.
class PastConnectionsData {
  const PastConnectionsData({
    required this.passed,
    required this.ended,
    required this.pendingIncomingCount,
  });

  final List<PassedConnection> passed;
  final List<EndedConnection> ended;
  final int pendingIncomingCount;

  factory PastConnectionsData.fromCallable(Map<String, dynamic> data) {
    PassedConnection parsePassed(Map<dynamic, dynamic> item) {
      return PassedConnection(
        uid: item['uid']?.toString() ?? '',
        displayName: item['displayName']?.toString() ?? 'Member',
        passedAtMs: (item['passedAtMs'] as num?)?.toInt() ?? 0,
      );
    }

    EndedConnection parseEnded(Map<dynamic, dynamic> item) {
      EndedConnectionNote? note;
      final rawNote = item['note'];
      if (rawNote is Map) {
        note = EndedConnectionNote(
          text: rawNote['text']?.toString() ?? '',
          fromUid: rawNote['fromUid']?.toString() ?? '',
          mine: rawNote['mine'] == true,
        );
      }
      return EndedConnection(
        uid: item['uid']?.toString() ?? '',
        displayName: item['displayName']?.toString() ?? 'Member',
        endedAtMs: (item['endedAtMs'] as num?)?.toInt() ?? 0,
        endedByMe: item['endedByMe'] == true,
        note: note,
        requestState: item['requestState']?.toString() ?? 'none',
        cooldownUntilMs: (item['cooldownUntilMs'] as num?)?.toInt(),
        canRequest: item['canRequest'] == true,
      );
    }

    final rawPassed = data['passed'];
    final rawEnded = data['ended'];
    return PastConnectionsData(
      passed: rawPassed is List
          ? rawPassed
              .whereType<Map>()
              .map(parsePassed)
              .where((row) => row.uid.isNotEmpty)
              .toList(growable: false)
          : const [],
      ended: rawEnded is List
          ? rawEnded
              .whereType<Map>()
              .map(parseEnded)
              .where((row) => row.uid.isNotEmpty)
              .toList(growable: false)
          : const [],
      pendingIncomingCount:
          (data['pendingIncomingCount'] as num?)?.toInt() ?? 0,
    );
  }
}

const List<String> _monthNames = <String>[
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String _monthYear(DateTime? value) {
  if (value == null) return '';
  return '${_monthNames[value.month - 1]} ${value.year}';
}

String _fullDate(DateTime? value) {
  if (value == null) return '';
  return '${_monthNames[value.month - 1]} ${value.day}, ${value.year}';
}

/// Pushes the Past Connections surface onto [context]'s navigator.
/// Shared by the Profile entry and the push-notification deep link
/// for reconnection requests (X7), so both land in exactly the same
/// place.
Future<void> openPastConnectionsRoute(BuildContext context) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => const PastConnectionsScreen(),
    ),
  );
}

/// Past Connections (spec §5b.3–§5b.5): the owner-private Profile
/// surface holding the Passed group and the Ended connections group.
/// Blocked people never appear here — the callable excludes them.
class PastConnectionsScreen extends StatefulWidget {
  const PastConnectionsScreen({
    super.key,
    this.loadPastConnections,
    this.returnPassedProfile,
    this.dismissPassedProfile,
    this.requestReconnect,
    this.respondToReconnect,
    this.dismissEndedConnection,
    this.loadPhotos,
  });

  final PastConnectionsLoader? loadPastConnections;
  final PastConnectionsUidAction? returnPassedProfile;
  final PastConnectionsUidAction? dismissPassedProfile;
  final PastConnectionsUidAction? requestReconnect;
  final PastConnectionsRespondAction? respondToReconnect;
  final PastConnectionsUidAction? dismissEndedConnection;
  final PastConnectionsPhotoLoader? loadPhotos;

  @override
  State<PastConnectionsScreen> createState() => _PastConnectionsScreenState();
}

class _PastConnectionsScreenState extends State<PastConnectionsScreen> {
  PastConnectionsService? _serviceInstance;
  ProfileMediaService? _mediaInstance;

  PastConnectionsService get _service =>
      _serviceInstance ??= PastConnectionsService();

  late Future<PastConnectionsData> _future;
  final Set<String> _actingOn = {};
  final Map<String, Future<List<VisibleProfilePhoto>>> _photoFutures = {};

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<PastConnectionsData> _load() async {
    final loader = widget.loadPastConnections;
    final raw =
        loader != null ? await loader() : await _service.loadPastConnections();
    return PastConnectionsData.fromCallable(raw);
  }

  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  Future<List<VisibleProfilePhoto>> _photosFor(String uid) {
    return _photoFutures.putIfAbsent(uid, () {
      final loader = widget.loadPhotos;
      if (loader != null) return loader(uid);
      _mediaInstance ??= ProfileMediaService();
      return _mediaInstance!.listVisiblePhotos(uid);
    });
  }

  Future<void> _runAction(
    String uid,
    Future<void> Function() action, {
    required String successMessage,
  }) async {
    if (_actingOn.contains(uid)) return;
    setState(() => _actingOn.add(uid));
    try {
      await action();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successMessage)),
      );
      _reload();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not do that right now. Please try again.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _actingOn.remove(uid));
    }
  }

  Future<void> _confirmDismissPassed(PassedConnection row) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove this pass?'),
        content: Text(
          'Removing ${row.displayName} from this list is final. '
          'They will stay out of your Discover and cannot be brought '
          'back from here.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final action = widget.dismissPassedProfile;
    await _runAction(
      row.uid,
      () => action != null
          ? action(row.uid)
          : _service.dismissPassedProfile(row.uid),
      successMessage: 'Removed.',
    );
  }

  Future<void> _confirmForget(EndedConnection row) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget this connection?'),
        content: Text(
          'Forgetting ${row.displayName} is final from your side. '
          'This connection will leave your list and you will not be '
          'able to request a reconnection with them.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Forget'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final action = widget.dismissEndedConnection;
    await _runAction(
      row.uid,
      () => action != null
          ? action(row.uid)
          : _service.dismissEndedConnection(row.uid),
      successMessage: 'Forgotten.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Past Connections')),
      body: FutureBuilder<PastConnectionsData>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError || !snapshot.hasData) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_outlined, size: 40),
                    const SizedBox(height: 12),
                    const Text(
                      'Could not load your past connections.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: _reload,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            );
          }
          final data = snapshot.data!;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Text(
                'Passed',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              const Text(
                'People you passed on in Discover. Returning someone '
                'only changes your own queue — they are not told.',
              ),
              const SizedBox(height: 8),
              if (data.passed.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('No passed profiles to show.'),
                )
              else
                ...data.passed.map((row) => _passedRow(context, row)),
              const SizedBox(height: 4),
              const Text(
                "Passes older than 12 months can't be brought back. "
                'This list shows your most recent 200 passes.',
              ),
              const SizedBox(height: 28),
              Text(
                'Ended connections',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              const Text(
                'Connections that ended. A reconnection only happens '
                'when the other person accepts.',
              ),
              const SizedBox(height: 8),
              if (data.ended.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('No ended connections to show.'),
                )
              else
                ...data.ended.map((row) => _endedRow(context, row)),
            ],
          );
        },
      ),
    );
  }

  Widget _passedRow(BuildContext context, PassedConnection row) {
    final busy = _actingOn.contains(row.uid);
    final passedAt = row.passedAt;
    return Card(
      child: ListTile(
        leading: _PastAvatar(
          name: row.displayName,
          photoFuture: _photosFor(row.uid),
        ),
        title: Text(row.displayName),
        subtitle: Text(
          passedAt == null ? 'Passed' : 'Passed ${_fullDate(passedAt)}',
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(
              onPressed: busy
                  ? null
                  : () {
                      final action = widget.returnPassedProfile;
                      _runAction(
                        row.uid,
                        () => action != null
                            ? action(row.uid)
                            : _service.returnPassedProfile(row.uid),
                        successMessage: 'Back in your Discover.',
                      );
                    },
              child: const Text('Return to my Discover'),
            ),
            IconButton(
              onPressed: busy ? null : () => _confirmDismissPassed(row),
              icon: const Icon(Icons.close_rounded),
              tooltip: 'Remove this pass for good',
            ),
          ],
        ),
      ),
    );
  }

  Widget _endedRow(BuildContext context, EndedConnection row) {
    final busy = _actingOn.contains(row.uid);
    final note = row.note;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              leading: _PastAvatar(
                name: row.displayName,
                photoFuture: _photosFor(row.uid),
              ),
              title: Text(row.displayName),
              subtitle: Text(
                'Connected to you · ended ${_monthYear(row.endedAt)}',
              ),
              trailing: TextButton(
                onPressed: busy ? null : () => _confirmForget(row),
                child: const Text('Forget'),
              ),
            ),
            if (note != null && note.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  note.mine
                      ? 'You left a note: ${note.text}'
                      : '${row.displayName} left a note: ${note.text}',
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
              child: _endedStateActions(context, row, busy),
            ),
          ],
        ),
      ),
    );
  }

  Widget _endedStateActions(
    BuildContext context,
    EndedConnection row,
    bool busy,
  ) {
    switch (row.requestState) {
      case 'pending_incoming':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${row.displayName} wants to reconnect'),
            const SizedBox(height: 4),
            Row(
              children: [
                FilledButton(
                  onPressed: busy ? null : () => _respond(row, accept: true),
                  child: const Text('Accept'),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: busy ? null : () => _respond(row, accept: false),
                  child: const Text('Decline'),
                ),
              ],
            ),
          ],
        );
      case 'pending_outgoing':
        return const Text('Request sent — waiting for their answer.');
      case 'declined_cooldown':
        return Text(
          'Declined · you can ask again after ${_fullDate(row.cooldownUntil)}',
        );
      case 'route_closed':
        return const Text('Reconnection is closed for this connection.');
      case 'none':
        if (!row.canRequest) {
          return const Text('Reconnection is not available.');
        }
        return Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonal(
            onPressed: busy
                ? null
                : () {
                    final action = widget.requestReconnect;
                    _runAction(
                      row.uid,
                      () => action != null
                          ? action(row.uid)
                          : _service.requestReconnect(row.uid),
                      successMessage: 'Request sent.',
                    );
                  },
            child: const Text('Request to reconnect'),
          ),
        );
      default:
        // An unrecognised state (including one the backend adds later)
        // fails closed: no action is offered.
        return const Text('Reconnection is not available.');
    }
  }

  Future<void> _respond(EndedConnection row, {required bool accept}) {
    final action = widget.respondToReconnect;
    return _runAction(
      row.uid,
      () => action != null
          ? action(row.uid, accept)
          : _service.respondToReconnect(row.uid, accept),
      successMessage: accept ? 'You reconnected.' : 'Declined.',
    );
  }
}

/// The existing photo path in miniature (same three-state pattern as
/// the Messages picker and My Circle): the visible photo when there is
/// one, a quiet loading box while it loads, and the member's initial
/// otherwise — including when the photo itself fails to load.
class _PastAvatar extends StatelessWidget {
  const _PastAvatar({required this.name, required this.photoFuture});

  final String name;
  final Future<List<VisibleProfilePhoto>> photoFuture;

  Widget _fallback(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Text(
          name.isEmpty ? 'M' : name.characters.first.toUpperCase(),
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: colors.onSecondaryContainer,
                fontWeight: FontWeight.w800,
              ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 48,
      child: ClipOval(
        child: FutureBuilder<List<VisibleProfilePhoto>>(
          future: photoFuture,
          builder: (context, snapshot) {
            final photos = snapshot.data ?? const <VisibleProfilePhoto>[];
            if (photos.isNotEmpty) {
              return Image.network(
                photos.first.url.toString(),
                width: double.infinity,
                height: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => _fallback(context),
              );
            }
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const ColoredBox(
                color: Color(0xFF21122F),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            return _fallback(context);
          },
        ),
      ),
    );
  }
}
