import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

final privatePlaybackSyncProvider = Provider((_) => PrivatePlaybackSync());

/// A report FIFO inside one player is not enough: popping its route does not
/// cancel an in-flight HTTP request. Keep the final writes visible to the next
/// player/continue-watching read even after that route has gone away.
class PrivatePlaybackSync {
  final _finishing = <String, Future<void>>{};

  Future<void> settled(String account) =>
      _finishing[account] ?? Future<void>.value();

  void finishing(String account, Future<void> finalWrites) {
    // A media server also tracks "now playing" per device, so fence the whole
    // connection, not just this item's ID. Other accounts need not wait.
    final previous = _finishing[account];
    final done = Future.wait<void>([
      ?previous,
      finalWrites,
    ]).then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _finishing[account] = done;
    unawaited(
      done.then((_) {
        if (identical(_finishing[account], done)) _finishing.remove(account);
      }),
    );
  }
}
