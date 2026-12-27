import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:rempart_app/app/theme.dart';
import 'package:rempart_app/data/services/enregistreur_vocal.dart';
import 'package:rempart_app/presentation/widgets/chat/message_input.dart';

/// Un micro dont le démarrage et l'arrêt prennent le temps qu'on veut.
class _Micro extends Fake implements RecordPlatform {
  // Créées à l'usage, donc dans la zone du test : créées dans le setUp,
  // l'horloge simulée ne les ferait jamais aboutir.
  Completer<void>? _demarrage;
  Completer<void>? _arret;
  Completer<void> get demarrage => _demarrage ??= Completer<void>();
  Completer<void> get arret => _arret ??= Completer<void>();
  int demarrages = 0;
  int abandons = 0;
  int arrets = 0;

  @override
  Future<void> create(String id) async {}
  @override
  Future<bool> hasPermission(String id, {bool request = true}) async => true;
  @override
  Stream<RecordState> onStateChanged(String id) => const Stream.empty();
  @override
  Stream<RecordStop> onStopped(String id) => const Stream.empty();
  @override
  Future<bool> isRecording(String id) async => false;
  @override
  Future<Amplitude> getAmplitude(String id) async =>
      Amplitude(current: -20, max: 0);

  @override
  Future<void> start(String id, RecordConfig config, {required String path}) {
    demarrages++;
    return demarrage.future;
  }

  @override
  Future<String?> stop(String id) async {
    arrets++;
    await arret.future;
    return null;
  }

  @override
  Future<void> cancel(String id) async => abandons++;
  @override
  Future<void> dispose(String id) async {}
}

class _Dossiers extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  @override
  Future<String?> getTemporaryPath() async => Directory.systemTemp.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final micro = _Micro();
  RecordPlatform.instance = micro;

  setUp(() {
    micro
      .._demarrage = null
      .._arret = null
      ..demarrages = 0
      ..abandons = 0
      ..arrets = 0;
    PathProviderPlatform.instance = _Dossiers();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('rempart/maj'),
      (_) async => null,
    );
  });

  Widget barre() => MaterialApp(
        theme: RempartTheme.light,
        home: Scaffold(
          body: Column(
            children: [
              const Expanded(child: SizedBox()),
              MessageInput(onSend: (_) {}, onVocal: (_) {}),
            ],
          ),
        ),
      );

  /// Le paquet met ses appels à la suite : il faut plusieurs tours.
  Future<void> avancer(WidgetTester t) async {
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 10));
      // Annuler un flux rend un futur de la zone racine.
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  }

  Future<void> ranger(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await avancer(t);
    unawaited(EnregistreurVocal.instance.libererPourTest());
    await avancer(t);
  }

  final boutonMicro = find.byTooltip('Message vocal');

  testWidgets('quitter pendant le démarrage rend le micro', (t) async {
    await t.pumpWidget(barre());
    await t.tap(boutonMicro);
    await avancer(t);
    await t.pumpWidget(const SizedBox());
    micro.demarrage.complete();
    await avancer(t);
    expect(micro.abandons, 1);
    expect(EnregistreurVocal.instance.enCours, isFalse);
    await ranger(t);
  });

  testWidgets('deux appuis ne démarrent qu’un enregistrement', (t) async {
    await t.pumpWidget(barre());
    await t.tap(boutonMicro);
    await t.tap(boutonMicro);
    await avancer(t);
    micro.demarrage.complete();
    await avancer(t);
    expect(micro.demarrages, 1);
    await ranger(t);
  });

  testWidgets('deux appuis sur envoyer n’arrêtent qu’une fois', (t) async {
    await t.pumpWidget(barre());
    await t.tap(boutonMicro);
    micro.demarrage.complete();
    await avancer(t);
    final envoyer = find.byTooltip('Envoyer');
    await t.tap(envoyer);
    await t.tap(envoyer, warnIfMissed: false);
    await avancer(t);
    micro.arret.complete();
    await avancer(t);
    expect(micro.arrets, 1);
    await ranger(t);
  });
}
