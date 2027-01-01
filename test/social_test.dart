import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import '../lib/models/social.dart';
import '../lib/services/chat_crypto.dart';
import '../lib/services/chat_media.dart';

List<int> hex(String s) => [for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)];

void main() {
  String context({String sender = 'ana', String id = 'm1'}) => ChatCrypto.messageContext(
      friendshipId: 'f', messageId: id, senderId: sender, senderKeyId: 'k1', recipientKeyId: 'k2');

  test('os dois amigos leem; um terceiro, não', () async {
    final ana = await ChatCrypto.newKeyPair(), bia = await ChatCrypto.newKeyPair(), eva = await ChatCrypto.newKeyPair();
    final keyAna = await ChatCrypto.conversationKey(ana, bia.publicKey, 'f');
    final keyBia = await ChatCrypto.conversationKey(bia, ana.publicKey, 'f');
    const text = 'Paguei a luz 💡\nR\$ 171,72 — ok?';
    final sealed = await ChatCrypto.encryptMessage(text, keyAna, context());
    expect(await ChatCrypto.decryptMessage(sealed.nonce, sealed.body, keyBia, context()), text);
    expect(await ChatCrypto.decryptMessage(sealed.nonce, sealed.body, keyAna, context()), text);
    expect(sealed.nonce, hasLength(16));
    expect(utf8.decode(base64Decode(sealed.body), allowMalformed: true), isNot(contains('luz')));

    final again = await ChatCrypto.encryptMessage(text, keyAna, context());
    expect(again.nonce, isNot(sealed.nonce));

    for (final peer in [ana, bia]) {
      final key = await ChatCrypto.conversationKey(eva, peer.publicKey, 'f');
      expect(ChatCrypto.decryptMessage(sealed.nonce, sealed.body, key, context()), throwsA(isA<UnreadableMessage>()));
    }
    // Outra conversa das mesmas pessoas usa outra chave.
    final other = await ChatCrypto.conversationKey(bia, ana.publicKey, 'g');
    expect(ChatCrypto.decryptMessage(sealed.nonce, sealed.body, other, context()), throwsA(isA<UnreadableMessage>()));
  });

  test('adulteração no servidor é detectada', () async {
    final ana = await ChatCrypto.newKeyPair(), bia = await ChatCrypto.newKeyPair();
    final key = await ChatCrypto.conversationKey(ana, bia.publicKey, 'f');
    final sealed = await ChatCrypto.encryptMessage('oi', key, context());
    final bytes = base64Decode(sealed.body)..[0] ^= 1;
    expect(ChatCrypto.decryptMessage(sealed.nonce, base64Encode(bytes), key, context()), throwsA(isA<UnreadableMessage>()));
    expect(ChatCrypto.decryptMessage(sealed.nonce, sealed.body, key, context(sender: 'bia')), throwsA(isA<UnreadableMessage>()));
    expect(ChatCrypto.decryptMessage(sealed.nonce, sealed.body, key, context(id: 'm2')), throwsA(isA<UnreadableMessage>()));
    expect(ChatCrypto.conversationKey(ana, base64Encode(List.filled(32, 0)), 'f'), throwsA(anything));
  });

  // Chave da conversa e texto cifrado calculados à parte, com o Node.
  test('confere com outra implementação', () async {
    final alice = ChatKeyPair('hSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=',
        hex('77076d0a7318a57d3c16c17251b26645df4c2f92ebc0992ac177fba51db92c2a'));
    final key = await ChatCrypto.conversationKey(alice,
        base64Encode(hex('de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f')), 'f');
    expect(await key.extractBytes(), hex('ecbd9d70c042fdeff2ac1647a3eb1ec028d4cc8f39d48cb4055387033b76096c'));
    expect(await ChatCrypto.decryptMessage('AQEBAQEBAQEBAQEB', 'mqALgfopDFCR3PcML21czv1lPxSavVl+il3NoQ0I', key, context()), 'Olá, é teste');
  });

  test('senha das conversas abre a chave; a errada, não', () async {
    final pair = await ChatCrypto.newKeyPair();
    final wrapped = await ChatCrypto.wrap(pair, 'senha certa é', iterations: 1000);
    expect(wrapped.wrapped, hasLength(80)); // limites da tabela no banco
    expect(wrapped.salt, hasLength(24));
    final opened = await ChatCrypto.unwrap(wrapped, 'senha certa é');
    expect(opened.privateKey, pair.privateKey);
    expect(ChatCrypto.unwrap(wrapped, 'senha errada'), throwsA(isA<WrongSecret>()));
    final other = await ChatCrypto.newKeyPair();
    expect(ChatCrypto.unwrap(WrappedKey(publicKey: other.publicKey, wrapped: wrapped.wrapped,
        salt: wrapped.salt, iterations: 1000), 'senha certa é'), throwsA(isA<WrongSecret>()));
    expect(ChatCrypto.iterations, greaterThanOrEqualTo(600000));
  });

  test('segredo da biometria abre a chave', () async {
    final pair = await ChatCrypto.newKeyPair(), secret = ChatCrypto.randomBytes(32);
    final wrapped = await ChatCrypto.wrapWithSecret(pair, secret);
    expect((await ChatCrypto.unwrapWithSecret(wrapped, secret, pair.publicKey)).privateKey, pair.privateKey);
    expect(ChatCrypto.unwrapWithSecret(wrapped, ChatCrypto.randomBytes(32), pair.publicKey), throwsA(isA<WrongSecret>()));
    expect(() => ChatCrypto.wrapWithSecret(pair, const []), throwsA(isA<WrongSecret>()));
  });

  test('código de segurança é igual nos dois lados', () async {
    final a = await ChatCrypto.newKeyPair(), b = await ChatCrypto.newKeyPair(), c = await ChatCrypto.newKeyPair();
    final code = await ChatCrypto.securityCode(a.publicKey, b.publicKey);
    expect(code, matches(RegExp(r'^(\d{5} ){11}\d{5}$')));
    expect(await ChatCrypto.securityCode(b.publicKey, a.publicKey), code);
    expect(await ChatCrypto.securityCode(a.publicKey, c.publicKey), isNot(code));
  });

  test('data e hora das mensagens', () {
    final now = DateTime(2027, 1, 1, 0, 5);
    expect(chatDay(DateTime(2027, 1, 1, 0, 1), now), 'Hoje');
    expect(chatDay(DateTime(2026, 12, 31, 23, 59), now), 'Ontem');
    expect(chatDay(DateTime(2026, 12, 30, 23, 59), now), '30/12/2026');
    expect(chatTime(DateTime(2027, 1, 1, 9, 7)), '09:07');
    expect(chatListTime(DateTime(2026, 12, 31, 8), now), 'Ontem');
    expect(chatListTime(DateTime(2027, 1, 1, 0, 1), now), '00:01');
  });

  test('situação do pedido e iniciais', () {
    Friend friend(String status, {bool incoming = false}) => Friend.fromMap({
      'id': 'f', 'status': status, 'incoming': incoming, 'archived': false, 'email': 'a@b.c',
      'created_at': '2026-12-31T22:00:00+00:00', 'unread': 0, 'last': null, 'keys': null});
    expect(friend('declined').isConversation, isFalse);
    expect(friend('declined').title, 'a@b.c');
    expect(friend('ended').isConversation, isFalse);
    expect(friend('accepted').isConversation, isTrue);
    expect(initials('Adrian Sodré da Silva'), 'AS');
    expect(initials(' '), '?');
  });

  test('foto e áudio: só abrem com a chave e na mensagem certa', () async {
    final key = ChatCrypto.randomBytes(32), file = List<int>.generate(5000, (i) => i % 251);
    final sealed = await ChatCrypto.encryptFile(file, key, 'f|m|media');
    expect(sealed.length, file.length + 28);
    expect(await ChatCrypto.decryptFile(sealed, key, 'f|m|media'), file);
    expect(ChatCrypto.decryptFile(sealed, key, 'f|outra|media'), throwsA(isA<UnreadableMessage>()));
    expect(ChatCrypto.decryptFile(sealed, ChatCrypto.randomBytes(32), 'f|m|media'), throwsA(isA<UnreadableMessage>()));
    expect(ChatCrypto.decryptFile(Uint8List(3), key, 'f|m|media'), throwsA(isA<UnreadableMessage>()));
  });

  test('mensagem de mídia', () {
    const media = ChatMedia(isImage: false, key: 'abc', mime: 'audio/mp4', ms: 65400);
    final back = ChatMedia.parse(media.toText())!;
    expect([back.isImage, back.key, back.ms, back.label], [false, 'abc', 65400, 'Áudio (1:05)']);
    expect(media.toText(), startsWith('Áudio (atualize'));
    expect(ChatMedia.parse('Foto de ontem'), isNull);
    expect(ChatMedia.parse('x\u0001{"t":"script","k":"a"}'), isNull);
    expect(ChatMedia.parse('x\u0001lixo'), isNull);
    expect(media.toText().length, lessThan(500));
  });

  test('formato vem do conteúdo, não do nome', () {
    Uint8List b(List<int> x) => Uint8List.fromList(x);
    expect(mediaMime(b([0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
    expect(mediaMime(b([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 1])), 'audio/mp4');
    expect(mediaMime(b([0x1A, 0x45, 0xDF, 0xA3])), 'audio/webm');
    expect(mediaMime(b(utf8.encode('<svg onload=x>'))), isNull);
    expect(mediaMime(b([])), isNull);
  });

  test('confirmação de leitura', () {
    final m = ChatMessage.fromMap({'id': 'm', 'friendship_id': 'f', 'sender_id': 'a', 'sender_key_id': 'k',
      'recipient_key_id': 'k', 'nonce': 'n', 'body': 'b', 'created_at': '2027-01-01T22:00:00.5+00:00'});
    expect(wasRead(m, null), isFalse);
    expect(wasRead(m, DateTime.parse('2027-01-01T22:00:00+00:00')), isFalse);
    expect(wasRead(m, DateTime.parse('2027-01-01T22:00:01+00:00')), isTrue);
  });
}
