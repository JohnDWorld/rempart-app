import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/encryption.dart' show KeyVerification;
import 'package:matrix/matrix.dart' show Client;
import 'package:rempart_app/data/providers/providers.dart';
import 'package:rempart_app/data/services/matrix_service.dart';
import 'package:rempart_app/presentation/screens/conversations/conversations_screen.dart';
import 'package:rempart_app/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show User;

/// Au retour, la requête de synchronisation en cours peut être morte : la
/// rejoindre faisait attendre son délai, plus de 30 s sans les messages.
class _Auth implements AuthService {
  @override
  User? get currentUser => null;

  @override
  Future<void> awaitE2eSetup() => Completer<void>().future;

  @override
  bool get miseEnPlaceDuCoffreEnCours => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Déjà synchronisé une fois.
class _Client implements Client {
  @override
  String? get prevBatch => 's1';

  @override
  bool get isUnknownSession => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Matrix implements MatrixService {
  final gestes = <String>[];

  @override
  final Client client = _Client();

  @override
  Future<KeyVerification?> demanderConfirmationDeSession() async => null;

  @override
  Future<void> syncNow() async => gestes.add('attendre');

  @override
  Future<void> resynchroniser() async => gestes.add('relancer');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('au retour, la synchronisation est relancée', (tester) async {
    final matrix = _Matrix();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authServiceProvider.overrideWithValue(_Auth()),
          matrixServiceProvider.overrideWithValue(matrix),
          sortedRoomsProvider.overrideWithValue(const []),
          demandesProvider.overrideWithValue(const []),
          matrixConnectionStateProvider.overrideWithValue(true),
          horsLigneProvider.overrideWith((ref) => Stream.value(false)),
          coffrePretProvider.overrideWithValue(true),
          syncTickProvider.overrideWith((ref) => Stream.value(0)),
        ],
        child: const MaterialApp(home: ConversationsScreen()),
      ),
    );
    await tester.pump();
    expect(matrix.gestes, ['attendre']);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(matrix.gestes, ['attendre', 'relancer']);
  });
}
