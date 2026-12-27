import 'dart:async';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/services/lecteur_vocal.dart';

/// Le téléchargement d'un vocal peut durer : pendant ce temps on quitte la
/// conversation, ou on en touche un autre.
class _Vocal implements Event {
  _Vocal(String id) : eventId = EventId(id);

  @override
  final EventId eventId;

  @override
  String? get transactionId => null;

  final telechargement = Completer<MatrixFile>();

  void arrive() => telechargement.complete(
        MatrixFile(bytes: Uint8List(8), name: 'vocal.m4a'),
      );

  @override
  dynamic noSuchMethod(Invocation appel) {
    if (appel.memberName == #downloadAndDecryptAttachment) {
      return telechargement.future;
    }
    return super.noSuchMethod(appel);
  }
}

class _Sortie extends Fake implements AudioplayersPlatformInterface {
  final lancees = <String>[];
  final _sources = <String>[];
  final _evenements = <String, StreamController<AudioEvent>>{};

  StreamController<AudioEvent> _flux(String id) => _evenements.putIfAbsent(
        id,
        StreamController<AudioEvent>.broadcast,
      );

  @override
  Stream<AudioEvent> getEventStream(String playerId) => _flux(playerId).stream;

  @override
  Future<void> create(String playerId) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode mode) async {}
  @override
  Future<void> stop(String playerId) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double rate) async {}
  @override
  Future<void> resume(String playerId) async => lancees.add(_sources.last);

  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {
    _sources.add('${bytes.length}');
    scheduleMicrotask(
      () => _flux(playerId).add(
        const AudioEvent(
          eventType: AudioEventType.prepared,
          isPrepared: true,
        ),
      ),
    );
  }

  @override
  Future<int?> getCurrentPosition(String playerId) async => 0;
  @override
  Future<int?> getDuration(String playerId) async => 0;
}

class _Global extends Fake implements GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sortie = _Sortie();
  AudioplayersPlatformInterface.instance = sortie;
  GlobalAudioplayersPlatformInterface.instance = _Global();
  final lecteur = LecteurVocal.instance;

  setUp(() {
    sortie.lancees.clear();
    lecteur.etatPourTest();
  });

  test('un vocal ne démarre pas après qu’on a quitté la conversation', () async {
    final vocal = _Vocal('quitte');
    final ecoute = lecteur.basculer(vocal, vitesse: 1);
    await lecteur.arreter();
    vocal.arrive();
    await ecoute;
    expect(sortie.lancees, isEmpty);
  });

  test('le dernier vocal touché est celui qui joue', () async {
    final premier = _Vocal('premier');
    final second = _Vocal('second');
    final a = lecteur.basculer(premier, vitesse: 1);
    final b = lecteur.basculer(second, vitesse: 1);
    second.arrive();
    await b;
    premier.arrive();
    await a;
    expect(sortie.lancees, hasLength(1));
    expect(lecteur.enChargement('second'), isFalse);
    lecteur.etatPourTest(cle: 'x');
  });
}
