import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/speech/device_transcriber.dart';
import 'package:expense_tracker/services/speech/speech_transcriber.dart';

/// V3's claim: speech becomes text, and every way it can fail says
/// something a person can act on.
///
/// No device and no plugin: the engine and the permission check are ports,
/// and these drive them by hand. The point of the suite is the mapping from
/// a platform's error strings — which are not for showing to anybody — to
/// the handful of things that actually went wrong.
void main() {
  late _FakeEngine engine;
  late _FakePermission permission;
  late DeviceSpeechTranscriber transcriber;

  setUp(() {
    engine = _FakeEngine();
    permission = _FakePermission();
    transcriber = DeviceSpeechTranscriber(
      engine: engine,
      permission: permission,
    );
  });

  tearDown(() => transcriber.dispose());

  group('a session that works', () {
    test('partials arrive as they are recognised', () async {
      final heard = <SpeechResult>[];
      transcriber.results.listen(heard.add);
      await transcriber.start();

      engine.say('three');
      engine.say('three fifty');
      engine.say('three fifty for groceries');
      await pumpEventQueue();

      expect(heard.map((r) => r.text), [
        'three',
        'three fifty',
        'three fifty for groceries',
      ]);
      expect(heard.every((r) => !r.isFinal), isTrue);
    });

    test('the text is cumulative, so it can go straight in a field', () async {
      final heard = <SpeechResult>[];
      transcriber.results.listen(heard.add);
      await transcriber.start();

      // Android reports more than one final in a long session, each
      // carrying only its own fragment.
      engine.say('what did I spend', isFinal: true);
      engine.say('on food last month', isFinal: true);
      await pumpEventQueue();

      expect(heard.last.text, 'what did I spend on food last month');
      expect(heard.last.isFinal, isTrue);
    });

    test('a release stops rather than cancels', () async {
      await transcriber.start();
      await transcriber.stop();

      expect(engine.stopped, 1);
      expect(
        engine.cancelled,
        0,
        reason: 'cancel throws away what was said, which to somebody who '
            'just finished a sentence looks like the app losing it',
      );
    });

    test('a second session starts clean', () async {
      final heard = <SpeechResult>[];
      transcriber.results.listen(heard.add);

      await transcriber.start();
      engine.say('first question', isFinal: true);
      await transcriber.stop();

      await transcriber.start();
      engine.say('second');
      await pumpEventQueue();

      expect(heard.last.text, 'second');
    });

    test('isListening tracks the session', () async {
      expect(transcriber.isListening, isFalse);

      await transcriber.start();
      expect(transcriber.isListening, isTrue);

      await transcriber.stop();
      expect(transcriber.isListening, isFalse);
    });

    test('stopping a session nobody started does nothing', () async {
      await transcriber.stop();

      expect(engine.stopped, 0);
    });

    test('the ledger’s own words are passed to the engine', () async {
      await transcriber.start(contextualPhrases: ['Nikhil', 'Groceries']);

      expect(engine.phrases, ['Nikhil', 'Groceries']);
    });
  });

  group('before the microphone opens', () {
    test('a refusal this time can be asked again', () async {
      permission.status = MicPermissionStatus.denied;

      await expectLater(
        transcriber.start(),
        throwsA(
          isA<SpeechException>()
              .having((e) => e.failure, 'failure',
                  SpeechFailure.permissionDenied)
              .having((e) => e.isRetryable, 'isRetryable', isTrue)
              .having((e) => e.message, 'message', contains('again')),
        ),
      );
      expect(engine.listens, 0);
    });

    test('a refusal for good points at Settings', () async {
      permission.status = MicPermissionStatus.permanentlyDenied;

      await expectLater(
        transcriber.start(),
        throwsA(
          isA<SpeechException>()
              .having((e) => e.failure, 'failure',
                  SpeechFailure.permissionPermanentlyDenied)
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having((e) => e.message, 'message', contains('Settings')),
        ),
      );
    });

    test('a device with no recogniser says so, and says to type', () async {
      engine.initialises = false;

      await expectLater(
        transcriber.start(),
        throwsA(
          isA<SpeechException>()
              .having((e) => e.failure, 'failure', SpeechFailure.unavailable)
              .having((e) => e.isRetryable, 'isRetryable', isFalse)
              .having((e) => e.message, 'message', contains('type')),
        ),
      );
      expect(transcriber.isAvailable, isFalse);
    });

    test('the engine is reached once, not once per session', () async {
      await transcriber.start();
      await transcriber.stop();
      await transcriber.start();

      expect(engine.initialised, 1);
    });

    test('two sessions at once is a programming error, not a failure', () async {
      await transcriber.start();

      expect(transcriber.start, throwsA(isA<StateError>()));
    });
  });

  group('while listening', () {
    /// Each of these is a string the platform really returns, and the test
    /// is that it becomes something sayable.
    Future<SpeechException> failureFrom(
      String errorMsg, {
      bool permanent = false,
    }) async {
      final errors = <Object>[];
      transcriber.results.listen(null, onError: errors.add);
      await transcriber.start();

      engine.fail(errorMsg, permanent: permanent);
      await pumpEventQueue();

      expect(errors, hasLength(1));
      return errors.single as SpeechException;
    }

    test('holding the button and saying nothing', () async {
      final failure = await failureFrom('error_no_match');

      expect(failure.failure, SpeechFailure.noSpeech);
      expect(failure.isRetryable, isTrue);
      expect(failure.message, contains('again'));
    });

    test('a silence the engine gave up on', () async {
      final failure = await failureFrom('error_speech_timeout');

      expect(failure.failure, SpeechFailure.noSpeech);
    });

    test('an engine that wanted the network', () async {
      final failure = await failureFrom('error_network');

      expect(failure.failure, SpeechFailure.network);
      expect(failure.message, contains('network'));
    });

    test('no language pack', () async {
      final failure = await failureFrom(
        'error_language_not_supported',
        permanent: true,
      );

      expect(failure.failure, SpeechFailure.unavailable);
      expect(failure.message, contains('type'));
    });

    test('an unknown permanent error is treated as unavailable', () async {
      final failure = await failureFrom('error_client', permanent: true);

      expect(failure.failure, SpeechFailure.unavailable);
      expect(failure.isRetryable, isFalse);
    });

    test('an unknown passing error can be tried again', () async {
      final failure = await failureFrom('error_busy');

      expect(failure.failure, SpeechFailure.unknown);
      expect(failure.isRetryable, isTrue);
    });

    test('a failure ends the session', () async {
      transcriber.results.listen(null, onError: (_) {});
      await transcriber.start();

      engine.fail('error_no_match');
      await pumpEventQueue();

      expect(transcriber.isListening, isFalse);
    });

    test('the engine ending on its own is not an error', () async {
      final errors = <Object>[];
      transcriber.results.listen(null, onError: errors.add);
      await transcriber.start();

      // What a long silence looks like: Android closes the session itself.
      engine.status('notListening');
      await pumpEventQueue();

      expect(errors, isEmpty);
      expect(transcriber.isListening, isFalse);

      // A release then finds nothing to stop, and must not throw.
      await transcriber.stop();
      expect(engine.stopped, 0);
    });
  });

  group('after disposal', () {
    test('it cancels a session in flight rather than keeping the mic', () async {
      await transcriber.start();
      await transcriber.dispose();

      expect(engine.cancelled, 1);
    });

    test('results closes', () async {
      var closed = false;
      transcriber.results.listen(null, onDone: () => closed = true);

      await transcriber.dispose();
      await pumpEventQueue();

      expect(closed, isTrue);
    });

    test('starting again is a programming error', () async {
      await transcriber.dispose();

      expect(transcriber.start, throwsA(isA<StateError>()));
    });

    test('a late result from the engine is dropped, not thrown', () async {
      await transcriber.start();
      await transcriber.dispose();

      engine.say('too late');
      engine.fail('error_no_match');
      await pumpEventQueue();
      // Reaching here without an unhandled error is the assertion.
    });
  });
}

class _FakeEngine implements SpeechEngine {
  bool initialises = true;
  int initialised = 0;
  int listens = 0;
  int stopped = 0;
  int cancelled = 0;
  List<String> phrases = const [];

  void Function(String words, bool isFinal)? _onResult;
  void Function(String errorMsg, bool permanent)? _onError;
  void Function(String status)? _onStatus;

  /// What the recogniser heard.
  void say(String words, {bool isFinal = false}) =>
      _onResult?.call(words, isFinal);

  void fail(String errorMsg, {bool permanent = false}) =>
      _onError?.call(errorMsg, permanent);

  void status(String value) => _onStatus?.call(value);

  @override
  Future<bool> initialize({
    required void Function(String errorMsg, bool permanent) onError,
    required void Function(String status) onStatus,
  }) async {
    initialised++;
    _onError = onError;
    _onStatus = onStatus;
    return initialises;
  }

  @override
  Future<void> listen({
    required void Function(String words, bool isFinal) onResult,
    List<String> contextualPhrases = const [],
  }) async {
    listens++;
    _onResult = onResult;
    phrases = contextualPhrases;
  }

  @override
  Future<void> stop() async => stopped++;

  @override
  Future<void> cancel() async => cancelled++;
}

class _FakePermission implements MicPermission {
  MicPermissionStatus status = MicPermissionStatus.granted;
  int settingsOpened = 0;

  @override
  Future<MicPermissionStatus> request() async => status;

  @override
  Future<void> openSettings() async => settingsOpened++;
}
