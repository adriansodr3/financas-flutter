class BiometricException implements Exception {
  final String message;
  /// O aparelho não oferece o recurso: não adianta tentar de novo.
  final bool unsupported;
  const BiometricException(this.message, {this.unsupported = false});
  @override
  String toString() => message;
}
