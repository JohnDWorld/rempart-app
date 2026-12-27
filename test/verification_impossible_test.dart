import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/presentation/screens/settings/appareils_screen.dart';

import 'banc_conversation.dart';

// ignore: avoid_implementing_value_types
class _Cles implements DeviceKeys {
  @override
  bool get blocked => false;

  @override
  bool get verified => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Service extends ServiceFactice {
  _Service(super.client);

  @override
  String? get appareilCourant => 'CELUICI';

  @override
  Future<List<Device>> appareils() async => [Device(deviceId: 'AUTRE')];

  @override
  DeviceKeys? clesAppareil(String deviceId) => _Cles();

  @override
  Future<KeyVerification?> verifierAppareil(String deviceId) async =>
      throw Exception('hors ligne');
}

void main() {
  testWidgets('une vérification qui échoue se dit', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          matrixServiceProvider.overrideWithValue(_Service(clientFactice())),
        ],
        child: const MaterialApp(home: AppareilsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Vérifier cet appareil'));
    await tester.pump();

    expect(find.textContaining('Vérification impossible'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });
}
