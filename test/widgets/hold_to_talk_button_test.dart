import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/speech/speech_transcriber.dart';
import 'package:expense_tracker/widgets/chat/hold_to_talk_button.dart';
import 'package:expense_tracker/widgets/common/ai_orb.dart';

/// V4's claim: holding it opens the microphone, releasing it closes, and
/// the words come back without being sent anywhere.
void main() {
  late _FakeTranscriber speech;
  late List<String> heard;
  late List<SpeechException> failures;
  late List<String> hints;
  late int starts;
  late DateTime now;

  setUp(() {
    speech = _FakeTranscriber();
    heard = [];
    failures = [];
    hints = [];
    starts = 0;
    now = DateTime(2026, 12, 5, 10);
  });

  tearDown(() => speech.dispose());

  Future<void> open(WidgetTester tester, {bool enabled = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: HoldToTalkButton(
              transcriber: speech,
              enabled: enabled,
              animate: false,
              clock: () => now,
              onStart: () => starts++,
              onText: heard.add,
              onFailure: failures.add,
              onHint: hints.add,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Holds the button for [held], then lets go.
  Future<void> hold(
    WidgetTester tester, {
    Duration held = const Duration(seconds: 1),
    Future<void> Function()? whileHeld,
  }) async {
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToTalkButton)),
    );
    await tester.pump();
    await whileHeld?.call();
    now = now.add(held);
    await tester.pump(held);
    await gesture.up();
    await tester.pump();
  }

  testWidgets('holding it opens the microphone', (tester) async {
    await open(tester);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToTalkButton)),
    );
    await tester.pump();

    expect(speech.started, 1);
    expect(starts, 1);
    expect(speech.stopped, 0, reason: 'the finger is still down');

    await gesture.up();
    await tester.pump();
  });

  testWidgets('letting go stops, and never cancels', (tester) async {
    await open(tester);
    await hold(tester);

    expect(speech.stopped, 1);
    expect(
      speech.cancelled,
      0,
      reason: 'cancel discards what was said, which looks like a lost '
          'sentence to whoever just said it',
    );
  });

  testWidgets('the words come back as they are recognised', (tester) async {
    await open(tester);

    await hold(
      tester,
      whileHeld: () async {
        speech.say('three');
        speech.say('three fifty');
        await tester.pump();
      },
    );

    expect(heard, ['three', 'three fifty']);
  });

  testWidgets('nothing is sent — the words only come back', (tester) async {
    await open(tester);

    await hold(tester, whileHeld: () async {
      speech.say('record a 500 expense', isFinal: true);
      await tester.pump();
    });

    // The only thing this widget does with the text is hand it over. There
    // is no send on it, deliberately: a mis-heard amount must be readable
    // before it reaches an assistant that can write to the ledger.
    expect(heard.last, 'record a 500 expense');
    expect(failures, isEmpty);
  });

  testWidgets('it shows the orb while it is listening', (tester) async {
    await open(tester);

    expect(find.byType(AiOrb), findsNothing);
    expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToTalkButton)),
    );
    await tester.pump();

    expect(find.byType(AiOrb), findsOneWidget);
    expect(
      tester.widget<AiOrb>(find.byType(AiOrb)).state,
      AiOrbState.listening,
    );

    await gesture.up();
    await tester.pump();

    expect(find.byType(AiOrb), findsNothing);
    expect(find.byIcon(Icons.mic_none_rounded), findsOneWidget);
  });

  testWidgets('a tap is a misunderstanding, not a failure', (tester) async {
    await open(tester);

    await hold(tester, held: const Duration(milliseconds: 50));
    // What the engine reports when it was barely open.
    speech.fail(
      const SpeechException(SpeechFailure.noSpeech, 'nothing came through'),
    );
    await tester.pump();

    expect(hints, hasLength(1));
    expect(hints.single, contains('Hold'));
    expect(
      failures,
      isEmpty,
      reason: 'the user did nothing wrong except not know how it works',
    );
  });

  testWidgets('a real failure while held is reported', (tester) async {
    await open(tester);

    await hold(tester, whileHeld: () async {
      speech.fail(
        const SpeechException(SpeechFailure.network, 'no network'),
      );
      await tester.pump();
    });

    expect(failures, hasLength(1));
    expect(failures.single.failure, SpeechFailure.network);
    expect(hints, isEmpty);
  });

  testWidgets('a refused microphone is reported on the press', (tester) async {
    speech.failOnStart = const SpeechException(
      SpeechFailure.permissionDenied,
      'needs the microphone',
    );
    await open(tester);

    await hold(tester);

    expect(failures.single.failure, SpeechFailure.permissionDenied);
    expect(find.byType(AiOrb), findsNothing, reason: 'it never started');
  });

  testWidgets('disabled, it does not open the microphone', (tester) async {
    await open(tester, enabled: false);

    await hold(tester);

    expect(speech.started, 0);
    expect(starts, 0);
  });

  testWidgets('a press that ends before the engine starts still stops it', (
    tester,
  ) async {
    speech.startDelay = const Duration(milliseconds: 300);
    await open(tester);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToTalkButton)),
    );
    await tester.pump();
    // Up before start() has returned.
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      speech.stopped,
      greaterThanOrEqualTo(1),
      reason: 'a session nobody is holding must not be left open',
    );
  });

  testWidgets('a cancelled pointer closes the microphone too', (tester) async {
    await open(tester);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(HoldToTalkButton)),
    );
    now = now.add(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.cancel();
    await tester.pump();

    expect(speech.stopped, 1);
  });

  testWidgets('it announces itself as something to hold', (tester) async {
    await open(tester);

    expect(find.bySemanticsLabel('Hold to speak'), findsOneWidget);
  });
}

class _FakeTranscriber implements SpeechTranscriber {
  final _results = StreamController<SpeechResult>.broadcast();

  int started = 0;
  int stopped = 0;
  int cancelled = 0;
  bool listening = false;

  /// Thrown by [start], as a refused permission would be.
  SpeechException? failOnStart;

  /// Makes [start] slow, so a release can beat it.
  Duration? startDelay;

  void say(String text, {bool isFinal = false}) =>
      _results.add(SpeechResult(text: text, isFinal: isFinal));

  void fail(Object error) => _results.addError(error);

  @override
  bool get isAvailable => true;

  @override
  bool get isListening => listening;

  @override
  Stream<SpeechResult> get results => _results.stream;

  @override
  Future<void> start({List<String> contextualPhrases = const []}) async {
    if (startDelay != null) await Future<void>.delayed(startDelay!);
    if (failOnStart != null) throw failOnStart!;
    started++;
    listening = true;
  }

  @override
  Future<void> stop() async {
    stopped++;
    listening = false;
  }

  @override
  Future<void> dispose() async {
    cancelled++;
    if (!_results.isClosed) await _results.close();
  }
}
