import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

/// Par de chaves de uma pessoa. A privada só sai da memória cifrada, ou para o
/// armazenamento deste aparelho.
class ChatKeyPair {
  final String publicKey;
  final List<int> privateKey;
  const ChatKeyPair(this.publicKey, this.privateKey);
}

/// Chave privada cifrada com a senha das conversas; é o que o servidor guarda.
class WrappedKey {
  final String publicKey, wrapped, salt;
  final int iterations;
  const WrappedKey({required this.publicKey, required this.wrapped,
      required this.salt, required this.iterations});
}

class WrongSecret implements Exception {
  const WrongSecret();
}

class UnreadableMessage implements Exception {
  const UnreadableMessage();
}

/// Criptografia de ponta a ponta: X25519 + HKDF-SHA256 + AES-256-GCM.
/// O servidor só vê chaves públicas e textos cifrados.
class ChatCrypto {
  static const iterations = 600000;
  static final _x = X25519();
  static final _aes = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  static List<int> randomBytes(int n) {
    final r = Random.secure();
    return List<int>.generate(n, (_) => r.nextInt(256));
  }

  static Future<ChatKeyPair> newKeyPair() => _fromPrivate(randomBytes(32));

  static Future<ChatKeyPair> _fromPrivate(List<int> private) async {
    final pair = await _x.newKeyPairFromSeed(private);
    final public = await pair.extractPublicKey();
    return ChatKeyPair(base64Encode(public.bytes), private);
  }

  // ── Chave privada cifrada ───────────────────────────────────

  static Future<SecretKey> _passwordKey(String password, List<int> salt, int iterations) =>
      Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256)
          .deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);

  static Future<WrappedKey> wrap(ChatKeyPair pair, String password,
      {int iterations = ChatCrypto.iterations}) async {
    final salt = randomBytes(16);
    final key = await _passwordKey(password, salt, iterations);
    return WrappedKey(
      publicKey: pair.publicKey,
      wrapped: await _seal(pair.privateKey, key, pair.publicKey),
      salt: base64Encode(salt),
      iterations: iterations,
    );
  }

  static Future<ChatKeyPair> unwrap(WrappedKey w, String password) async =>
      _open(w.wrapped, await _passwordKey(password, base64Decode(w.salt), w.iterations), w.publicKey);

  /// Mesma proteção, com o segredo que o Face ID ou a digital libera.
  static Future<String> wrapWithSecret(ChatKeyPair pair, List<int> secret) async =>
      _seal(pair.privateKey, await _secretKey(secret), pair.publicKey);

  static Future<ChatKeyPair> unwrapWithSecret(String wrapped, List<int> secret, String publicKey) async =>
      _open(wrapped, await _secretKey(secret), publicKey);

  static Future<SecretKey> _secretKey(List<int> secret) {
    if (secret.length < 32) throw const WrongSecret();
    return _hkdf.deriveKey(secretKey: SecretKey(secret),
        nonce: utf8.encode('financas'), info: utf8.encode('financas-bio-v1'));
  }

  static Future<String> _seal(List<int> data, SecretKey key, String aad) async {
    final box = await _aes.encrypt(data,
        secretKey: key, nonce: randomBytes(12), aad: utf8.encode(aad));
    return base64Encode([...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  static Future<ChatKeyPair> _open(String wrapped, SecretKey key, String publicKey) async {
    final List<int> private;
    try {
      private = await _decrypt(base64Decode(wrapped), key, publicKey);
    } on SecretBoxAuthenticationError {
      throw const WrongSecret();
    }
    final pair = await _fromPrivate(private);
    if (pair.publicKey != publicKey) throw const WrongSecret();
    return pair;
  }

  static Future<List<int>> _decrypt(List<int> data, SecretKey key, String aad) {
    if (data.length < 28) throw SecretBoxAuthenticationError();
    return _aes.decrypt(
      SecretBox(data.sublist(12, data.length - 16),
          nonce: data.sublist(0, 12), mac: Mac(data.sublist(data.length - 16))),
      secretKey: key, aad: utf8.encode(aad));
  }

  // ── Mensagens ───────────────────────────────────────────────

  /// Só os dois participantes chegam a esta chave.
  static Future<SecretKey> conversationKey(
      ChatKeyPair mine, String peerPublicKey, String friendshipId) async {
    final shared = await _x.sharedSecretKey(
      keyPair: await _x.newKeyPairFromSeed(mine.privateKey),
      remotePublicKey: SimplePublicKey(base64Decode(peerPublicKey), type: KeyPairType.x25519),
    );
    final bytes = await shared.extractBytes();
    // Chave pública inválida, escolhida para anular o segredo.
    if (bytes.every((b) => b == 0)) throw const UnreadableMessage();
    return _hkdf.deriveKey(secretKey: SecretKey(bytes),
        nonce: utf8.encode(friendshipId), info: utf8.encode('financas-chat-v1'));
  }

  /// Amarra o texto cifrado à conversa, à mensagem e a quem enviou: trocar
  /// qualquer um deles no servidor torna a mensagem ilegível.
  static String messageContext({required String friendshipId, required String messageId,
          required String senderId, required String senderKeyId, required String recipientKeyId}) =>
      [friendshipId, messageId, senderId, senderKeyId, recipientKeyId].join('|');

  static Future<({String nonce, String body})> encryptMessage(
      String text, SecretKey key, String context) async {
    final box = await _aes.encrypt(utf8.encode(text),
        secretKey: key, nonce: randomBytes(12), aad: utf8.encode(context));
    return (nonce: base64Encode(box.nonce),
        body: base64Encode([...box.cipherText, ...box.mac.bytes]));
  }

  static Future<String> decryptMessage(
      String nonce, String body, SecretKey key, String context) async {
    try {
      return utf8.decode(await _decrypt([...base64Decode(nonce), ...base64Decode(body)], key, context));
    } on SecretBoxAuthenticationError {
      throw const UnreadableMessage();
    } on FormatException {
      throw const UnreadableMessage();
    }
  }

  // ── Fotos e áudios ──────────────────────────────────────────

  /// Cada arquivo tem a própria chave, sorteada, que viaja dentro da mensagem.
  static Future<Uint8List> encryptFile(List<int> bytes, List<int> key, String context) async {
    final box = await _aes.encrypt(bytes,
        secretKey: SecretKey(key), nonce: randomBytes(12), aad: utf8.encode(context));
    return Uint8List.fromList([...box.nonce, ...box.cipherText, ...box.mac.bytes]);
  }

  static Future<Uint8List> decryptFile(Uint8List sealed, List<int> key, String context) async {
    if (key.length != 32) throw const UnreadableMessage();
    try {
      return Uint8List.fromList(await _decrypt(sealed, SecretKey(key), context));
    } on SecretBoxAuthenticationError {
      throw const UnreadableMessage();
    }
  }

  /// 60 dígitos iguais nos dois aparelhos se ninguém trocou as chaves no caminho.
  static Future<String> securityCode(String a, String b) async {
    final keys = [a, b]..sort();
    final hash = (await Sha512().hash(utf8.encode('financas-code-v1|${keys.join('|')}'))).bytes;
    return [
      for (var i = 0; i < 12; i++)
        hash.sublist(i * 5, i * 5 + 5)
            .fold<int>(0, (n, byte) => (n * 256 + byte) % 100000)
            .toString().padLeft(5, '0'),
    ].join(' ');
  }
}
