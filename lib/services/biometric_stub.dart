import 'biometric_error.dart';

/// Fora do navegador vale a senha das conversas.
class Biometric {
  static Future<bool> available() async => false;

  static Future<({String id, List<int>? secret})> create(String name, List<int> salt) async =>
      throw const BiometricException('Este aparelho não oferece este recurso.', unsupported: true);

  static Future<List<int>> unlock(String id, List<int> salt) async =>
      throw const BiometricException('Este aparelho não oferece este recurso.', unsupported: true);
}
