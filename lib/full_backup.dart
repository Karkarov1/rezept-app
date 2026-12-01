import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file_saver/file_saver.dart';
import 'package:file_selector/file_selector.dart';

import 'backup.dart';
import 'offline_store.dart';
import 'recipe.dart';

class BackupCandidate {
  const BackupCandidate(this.data, {this.recipesOnly = false});
  final Map<String, dynamic> data;
  final bool recipesOnly;
  int get recipeCount => OfflineStore.rows(data['recipes']).length;
  int get journalCount => OfflineStore.rows(data['journal']).length;
}

/// One versioned ZIP covering the complete local database (including images).
/// Credentials and NAS sessions are intentionally NOT part of OfflineStore.
class FullBackup {
  static const _manifestFile = 'manifest.json';
  static const _dataFile = 'data.json';
  static const _format = 'mein-haushalt-backup';
  static const maxArchiveBytes = 32 * 1024 * 1024;
  static const maxDataBytes = 80 * 1024 * 1024;

  static Uint8List create(Map<String, dynamic> state, {DateTime? at}) {
    validate(state);
    final payload = utf8.encode(jsonEncode(state));
    if (payload.length > maxDataBytes) {
      throw const FormatException('Datenbestand zu groß für den ZIP-Export.');
    }
    final manifest = utf8.encode(jsonEncode({
      'format':_format,
      'schemaVersion':OfflineStore.schemaVersion,
      'createdAt':(at??DateTime.now()).toUtc().toIso8601String(),
      'dataFile':_dataFile,
      'dataBytes':payload.length,
      'sha256':sha256.convert(payload).toString(),
    }));
    final archive = Archive()
      ..addFile(ArchiveFile(_manifestFile,manifest.length,manifest))
      ..addFile(ArchiveFile(_dataFile,payload.length,payload));
    final zipped = ZipEncoder().encode(archive);
    if (zipped == null || zipped.length > maxArchiveBytes) {
      throw const FormatException('Backup ist zu groß.');
    }
    return Uint8List.fromList(zipped);
  }

  static BackupCandidate parse(List<int> bytes) {
    if (bytes.length > maxArchiveBytes) {
      throw const FormatException('Backup ist zu groß (maximal 32 MB).');
    }
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4b) {
      // Previous releases exported recipes as JSON only.
      final recipes = decodeRecipeBackup(utf8.decode(bytes));
      final state = OfflineStore.fresh()
        ..['recipes'] = recipes.map((r)=>r.toJson()).toList();
      return BackupCandidate(state,recipesOnly:true);
    }
    final archive = ZipDecoder().decodeBytes(bytes,verify:true);
    if (archive.files.length != 2 ||
        archive.files.any((file)=>!file.isFile ||
          (file.name != _manifestFile && file.name != _dataFile))) {
      throw const FormatException('Unbekannter ZIP-Inhalt.');
    }
    final manifestFile = archive.files.singleWhere((f)=>f.name==_manifestFile);
    final dataFile = archive.files.singleWhere((f)=>f.name==_dataFile);
    if (manifestFile.size > 4096 || dataFile.size > maxDataBytes) {
      throw const FormatException('Backup-Inhalt zu groß.');
    }
    final manifest = jsonDecode(utf8.decode(manifestFile.content));
    if (manifest is! Map || manifest['format'] != _format ||
        manifest['schemaVersion'] != OfflineStore.schemaVersion ||
        manifest['dataBytes'] != dataFile.size) {
      throw const FormatException('Backup-Version oder Inhalt ungültig.');
    }
    final actual = sha256.convert(dataFile.content).toString();
    if (actual != manifest['sha256']) {
      throw const FormatException('Backup-Prüfsumme stimmt nicht.');
    }
    final state = jsonDecode(utf8.decode(dataFile.content));
    if (state is! Map<String,dynamic>) {
      throw const FormatException('Ungültiger Datenbestand.');
    }
    validate(state);
    return BackupCandidate(state);
  }

  static void validate(Map<String,dynamic> state) {
    if (state['schemaVersion'] != OfflineStore.schemaVersion) {
      throw const FormatException('Unbekannte Datenbankversion.');
    }
    final ids=<String>{};
    for (final item in OfflineStore.rows(state['recipes'])) {
      final recipe=Recipe.fromJson(item);
      if (recipe.id.trim().isEmpty || recipe.title.trim().isEmpty ||
          recipe.basePortions < 1 || !ids.add(recipe.id)) {
        throw const FormatException('Ungültige oder doppelte Rezept-ID.');
      }
      if (recipe.photoDataUrl != null &&
          (recipe.photoDataUrl!.length > 8 * 1024 * 1024 ||
           !(recipe.photoDataUrl!.startsWith('data:image/jpeg;base64,') ||
             recipe.photoDataUrl!.startsWith('data:image/png;base64,') ||
             recipe.photoDataUrl!.startsWith('data:image/webp;base64,')))) {
        throw const FormatException('Ungültiges Rezeptfoto.');
      }
      for (final ingredient in recipe.ingredients) {
        if (ingredient.foodName.trim().isEmpty ||
            !ingredient.amount.isFinite || ingredient.amount < 0) {
          throw const FormatException('Ungültige Rezeptzutat.');
        }
      }
    }
    for (final key in ['pantry','prepared','plans','manualShopping','journal','tasks']) {
      if (state[key] is! List) {
        throw FormatException('Backup-Feld $key fehlt.');
      }
    }
    for (final lot in OfflineStore.rows(state['pantry'])) {
      final value=lot['quantity'];
      if (lot['foodName'] is! String || value is! num ||
          !value.isFinite || value < 0) {
        throw const FormatException('Ungültige Vorratsposition.');
      }
    }
    for (final key in ['operations','checkedShopping','settings','receiptMappings','photos']) {
      if (state[key] is! Map) throw FormatException('Backup-Feld $key fehlt.');
    }
  }

  static Future<void> download() async {
    final state=await OfflineStore.instance.read();
    final bytes=create(state);
    final now=DateTime.now();
    final date='${now.year}-${now.month.toString().padLeft(2,'0')}-${now.day.toString().padLeft(2,'0')}';
    await FileSaver.instance.saveFile(
      name:'mein-haushalt-backup-$date',
      bytes:bytes,fileExtension:'zip',mimeType:MimeType.custom,
      customMimeType:'application/zip');
  }

  static Future<BackupCandidate?> choose() async {
    const group=XTypeGroup(label:'Backup',extensions:['zip','json'],
      mimeTypes:['application/zip','application/json']);
    final file=await openFile(acceptedTypeGroups:[group]);
    if (file==null) return null;
    if (await file.length()>maxArchiveBytes) {
      throw const FormatException('Backup ist zu groß.');
    }
    return parse(await file.readAsBytes());
  }
}