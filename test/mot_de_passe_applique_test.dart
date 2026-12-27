import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rempart_app/core/utils/derivation_mot_de_passe.dart';
import 'package:rempart_app/services/auth_service.dart';
import 'package:rempart_app/services/connexion_derivee.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// La dérivation passe par la bibliothèque native, absente des tests.
class _SansNatif extends AuthService {
  _SansNatif(super.client);

  @override
  Future<SecretsDuMotDePasse> deriver(String motDePasse, {String? email}) async =>
      const SecretsDuMotDePasse(connexion: 'derivee', coffre: 'coffre');
}

/// Seul un refus net du mot de passe autorise à ramener le coffre : une limite
/// de débit ne dit rien de ce que le serveur connaît.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secrets = SecretsDuMotDePasse(connexion: 'derivee', coffre: 'coffre');

  String jeton() {
    String b(Map<String, Object> m) =>
        base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
    return '${b({'alg': 'HS256'})}.${b({'exp': 4102444800, 'sub': 'u'})}.x';
  }

  Future<AuthService> connecte(http.Response reponse) async {
    SharedPreferences.setMockInitialValues({});
    var connecte = false;
    final client = SupabaseClient(
      'http://comptes.test',
      'cle',
      authOptions: const AuthClientOptions(
        authFlowType: AuthFlowType.implicit,
        autoRefreshToken: false,
      ),
      httpClient: MockClient((requete) async {
        if (connecte) return reponse;
        connecte = true;
        return http.Response(
          jsonEncode({
            'access_token': jeton(),
            'refresh_token': 'r',
            'token_type': 'bearer',
            'expires_in': 3600,
            'user': {
              'id': 'u',
              'email': 'a@exemple.test',
              'aud': 'authenticated',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': <String, Object>{},
              'user_metadata': <String, Object>{},
            },
          }),
          200,
        );
      }),
    );
    await client.auth
        .signInWithPassword(email: 'a@exemple.test', password: 'x');
    return _SansNatif(client);
  }

  Future<bool?> demander(http.Response reponse) async =>
      (await connecte(reponse)).motDePasseApplique(secrets);

  final refus = http.Response(
    '{"code":400,"error_code":"invalid_credentials"}',
    400,
  );

  test('vérification : identifiants refusés, mot de passe faux', () async {
    final auth = await connecte(refus);
    expect(await auth.verifierMotDePasse('x'), isNull);
  });

  test('vérification : une limite de débit ne le dit pas faux', () async {
    final auth = await connecte(http.Response('{"code":429}', 429));
    await expectLater(
      auth.verifierMotDePasse('x'),
      throwsA(predicate<Object>(limiteDeDebit)),
    );
  });

  test("identifiants refusés : le serveur ne l'a pas pris", () async {
    expect(await demander(refus), isFalse);
  });

  test('limite de débit : on ne sait pas', () async {
    expect(await demander(http.Response('{"code":429}', 429)), isNull);
  });

  test('serveur en panne : on ne sait pas', () async {
    expect(await demander(http.Response('', 503)), isNull);
  });
}
