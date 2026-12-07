import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/features/player/engine/native_engine.dart';
import 'package:streambox/features/player/engine/video_engine_factory.dart';
import 'package:video_player/video_player.dart';

import 'clients.dart' hide main;

const _port = int.fromEnvironment('SB_FIXTURE_PORT');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in serverKinds) {
    testWidgets(
      'TV writer: ${kind.name} static original and real media clock',
      (tester) async {
        expect(Platform.isAndroid, isTrue);
        final c = FixtureClient(
          kind,
          _port,
          'A',
          emulator: const bool.fromEnvironment('SB_TV_EMULATOR'),
        );
        try {
          await c.loginAndBrowse();
          final stream = await c.adapter.resolve(c.episode);
          final relay = await c.relay(stream);
          final engine = createPrivateVideoEngine(
            hardwareDecode: true,
            sessionUri: relay.uri,
          );
          try {
            expect(engine, isA<NativeEngine>());
            await tester.pumpWidget(
              Directionality(
                textDirection: TextDirection.ltr,
                child: engine.buildVideoView(),
              ),
            );
            await engine.open(relay.uri.toString());
            await tester.pump();
            final player = tester
                .widget<VideoPlayer>(find.byType(VideoPlayer))
                .controller;
            expect(player.value.isInitialized, isTrue);
            expect(player.value.size, const Size(160, 96));
            expect(player.value.duration.inSeconds, 600);
            await c.adapter.report(
              c.episode,
              stream,
              ReportEvent.start,
              stream.position,
              false,
            );
            await engine.seek(seekTo);
            await engine.play();
            final timer = Stopwatch()..start();
            while (player.value.position <
                    seekTo + const Duration(seconds: 2) &&
                timer.elapsed < const Duration(seconds: 15)) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(
              player.value.position,
              greaterThan(seekTo + const Duration(seconds: 1)),
            );
            await engine.pause();
            final position = (await player.position)!;
            await c.adapter.report(
              c.episode,
              stream,
              ReportEvent.progress,
              position,
              true,
            );
            await c.adapter.report(
              c.episode,
              stream,
              ReportEvent.stop,
              position,
              true,
            );
            debugPrint('WRITTEN ${kind.name} ${position.inMicroseconds}');
          } finally {
            await tester.pumpWidget(const SizedBox());
            await engine.dispose();
            await relay.close();
          }
        } finally {
          c.adapter.close();
        }
      },
      skip: _port == 0,
    );
  }
}
