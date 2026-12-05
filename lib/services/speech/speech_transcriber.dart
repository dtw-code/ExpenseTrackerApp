/// Turning speech into text, as the rest of the app sees it.
///
/// An interface, for the same reason the key store is one: the device's own
/// recogniser is not the only way to do this, and a cloud transcriber —
/// which would send audio off the phone, and so needs its own line on the
/// privacy screen — should be a swap rather than a rewrite.
///
/// The shape is deliberately narrow. A caller starts a session, watches
/// [SpeechTranscriber.results] fill in, and stops. It never learns which
/// engine answered.
library;

import 'dart:async';

/// Why a session could not run, or stopped early.
///
/// Every one of these happens on real phones, so each gets a name and a
/// sentence a person can act on rather than a generic failure.
enum SpeechFailure {
  /// The user said no to the microphone this time.
  permissionDenied,

  /// The user said no and asked not to be asked again. Only a trip to the
  /// system settings helps, so the message has to say so.
  permissionPermanentlyDenied,

  /// No speech recognition on this device, or none that can be reached —
  /// no Google app, no language pack, a manufacturer that left it out.
  unavailable,

  /// The microphone was open and heard nothing worth returning.
  noSpeech,

  /// The engine needs the network and did not have it.
  network,

  /// Anything else the engine reported.
  unknown,
}

/// A failure, with the words to show for it.
///
/// The message lives here rather than in the widget so the same wording is
/// used wherever a session can fail, and so it can be asserted in a test.
class SpeechException implements Exception {
  const SpeechException(this.failure, this.message);

  final SpeechFailure failure;

  /// Ready to show. Says what happened and what would change it.
  final String message;

  /// True when retrying might work. A permission the user has turned off
  /// for good, or a device with no recogniser, will not fix itself.
  bool get isRetryable => switch (failure) {
    SpeechFailure.permissionPermanentlyDenied => false,
    SpeechFailure.unavailable => false,
    _ => true,
  };

  @override
  String toString() => 'SpeechException(${failure.name}): $message';
}

/// What has been heard so far in one session.
class SpeechResult {
  const SpeechResult({required this.text, required this.isFinal});

  /// Everything recognised in this session up to now, not just the latest
  /// fragment: a caller can put this straight in a text field.
  final String text;

  /// True for the engine's last word on the session. A caller that writes
  /// into an editable field does not need to care; one that acts on the
  /// text does.
  final bool isFinal;

  @override
  String toString() => 'SpeechResult("$text", isFinal: $isFinal)';
}

/// One at a time: a transcriber has a single session, and starting a second
/// before stopping the first is a programming error.
abstract class SpeechTranscriber {
  /// True once the engine has been reached and is usable.
  bool get isAvailable;

  /// True between a successful [start] and the session ending.
  bool get isListening;

  /// What has been heard, as it arrives.
  ///
  /// A broadcast stream, so the screen can listen and stop listening
  /// without ending the session. It closes when the transcriber is
  /// disposed, not when a session ends.
  ///
  /// Failures arrive in one of two places, by when they are knowable.
  /// Anything that can be settled before the microphone opens — a refused
  /// permission, a device with no recogniser — is thrown by [start].
  /// Anything the engine only discovers while listening arrives here as a
  /// [SpeechException] on the stream. A caller therefore has to handle
  /// both, and a caller that handles only one will look fine until the
  /// first time somebody holds the button and says nothing.
  Stream<SpeechResult> get results;

  /// Opens the microphone.
  ///
  /// Asks for permission if it has not been given. Throws
  /// [SpeechException] rather than returning a flag, because every reason
  /// this fails is something the user has to be told.
  ///
  /// [contextualPhrases] biases recognition towards words it would
  /// otherwise mangle. This is what the ledger's own vocabulary is for —
  /// the people money is owed to, the names of the categories — since a
  /// recogniser that has never met "Nikhil" will reach for "Nickel", and a
  /// name is exactly the part of a question that cannot be guessed from
  /// the rest of it.
  Future<void> start({List<String> contextualPhrases});

  /// Closes the microphone and lets the engine finish the sentence.
  ///
  /// Not the same as throwing the session away: a caller that wants what
  /// was said has to stop rather than abandon, which is why there is no
  /// `cancel` on this interface at all. The one on the plugin underneath
  /// discards the result, and getting the two confused reads as a bug in
  /// the app rather than a wrong call.
  Future<void> stop();

  /// Releases the engine and closes [results].
  Future<void> dispose();
}
