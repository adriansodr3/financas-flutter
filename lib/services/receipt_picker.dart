import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart' show ImagePicker, ImageSource;

/// Arquivo escolhido e ainda não enviado.
class PickedReceipt {
  final String name;
  final Uint8List bytes;
  const PickedReceipt(this.name, this.bytes);
}

/// Aviso em português que pode ser mostrado como está.
class ReceiptException implements Exception {
  final String message;
  const ReceiptException(this.message);
  @override
  String toString() => message;
}

const maxReceiptBytes = 5 * 1024 * 1024;

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

/// Extensão pelo conteúdo real, ou null se não for JPG, PNG ou PDF.
String? receiptExtension(Uint8List bytes) {
  if (_startsWith(bytes, const [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (_startsWith(bytes, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'png';
  if (_startsWith(bytes, const [0x25, 0x50, 0x44, 0x46, 0x2D])) return 'pdf';
  return null;
}

/// Primeira conferência, só para responder rápido. A que protege é a do
/// servidor (supabase/functions/receipts), que refaz tudo.
PickedReceipt checkReceipt(String name, Uint8List bytes, {bool reencoded = false}) {
  final actual = receiptExtension(bytes);
  final dot = name.lastIndexOf('.');
  var extension = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
  // O seletor de imagens regrava a foto (HEIC vira JPG) e mantém o nome antigo.
  if (reencoded && actual != null && actual != 'pdf') {
    final stem = (dot > 0 ? name.substring(0, dot) : '').replaceFirst(RegExp('^scaled_'), '');
    name = '${stem.isEmpty ? 'foto' : stem}.$actual';
    extension = actual;
  }
  if (!const ['jpg', 'jpeg', 'png', 'pdf'].contains(extension)) {
    throw const ReceiptException('Formato não aceito. Envie JPG, PNG ou PDF.');
  }
  if (actual != (extension == 'jpeg' ? 'jpg' : extension)) {
    throw const ReceiptException('O conteúdo do arquivo não corresponde à extensão.');
  }
  if (bytes.length > maxReceiptBytes) {
    throw const ReceiptException('O arquivo passa do limite de 5 MB.');
  }
  return PickedReceipt(name, bytes);
}

Future<PickedReceipt?> pickReceiptImage(ImageSource source, {double maxSide = 2000}) async {
  final file = await ImagePicker().pickImage(
      source: source, maxWidth: maxSide, maxHeight: maxSide, imageQuality: 85);
  if (file == null) return null;
  return checkReceipt(file.name, await file.readAsBytes(), reencoded: true);
}

Future<PickedReceipt?> pickReceiptPdf() async {
  final file = await openFile(acceptedTypeGroups: const [
    XTypeGroup(label: 'PDF', extensions: ['pdf'], mimeTypes: ['application/pdf']),
  ]);
  if (file == null) return null;
  if (await file.length() > maxReceiptBytes) {
    throw const ReceiptException('O arquivo passa do limite de 5 MB.');
  }
  return checkReceipt(file.name, await file.readAsBytes());
}
