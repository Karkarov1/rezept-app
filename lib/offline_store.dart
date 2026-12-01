import 'dart:convert';
import 'dart:math';

import 'package:sembast/sembast.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'offline_factory_stub.dart'
    if (dart.library.js_interop) 'offline_factory_web.dart' as platform;
import 'recipe.dart';

/// One local IndexedDB document for all app-owned information.
/// Writes are atomic Sembast transactions. No network request is performed.
class OfflineStore {
  OfflineStore._();
  static final OfflineStore instance = OfflineStore._();

  static const schemaVersion = 2;
  static const _dbName = 'mein_haushalt_offline_v1.db';
  static final _record = stringMapStoreFactory.store('documents').record('state');
  Future<Database>? _opening;

  Future<Database> get _database => _opening ??= _open();

  Future<Database> _open() async {
    final database = await platform.createFactory().openDatabase(_dbName);
    final existing = await _record.get(database);
    if (existing == null) {
      final migrated = await _migrateLegacy();
      await _record.put(database, migrated);
    }
    return database;
  }

  static String newId() {
    final random = Random.secure();
    return DateTime.now().microsecondsSinceEpoch.toString() + '-' +
        random.nextInt(1 << 30).toString();
  }

  static List<Map<String, dynamic>> rows(Object? value) {
    if (value is! List) return [];
    return value.map((item) => Map<String, dynamic>.from(item as Map)).toList();
  }

  static Map<String, dynamic> fresh() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'recipes': [Recipe.schinkenKaeseToast.toJson()],
        'pantry': <dynamic>[],
        'prepared': <dynamic>[],
        'plans': <dynamic>[],
        'manualShopping': <dynamic>[],
        'checkedShopping': <String, dynamic>{},
        'journal': <dynamic>[],
        'operations': <String, dynamic>{},
        'receiptMappings': <String, dynamic>{},
        'photos': <String, dynamic>{},
        'settings': <String, dynamic>{},
        'tasks': [
          {'id': 'default-vacuum', 'title': 'Staubsaugen', 'intervalDays': 7, 'lastDone': null},
          {'id': 'default-laundry', 'title': 'Wäsche waschen', 'intervalDays': 4, 'lastDone': null},
          {'id': 'default-tidy', 'title': 'Aufräumen', 'intervalDays': 4, 'lastDone': null},
          {'id': 'default-hair', 'title': 'Haare schneiden (inkl. Bart)', 'intervalDays': 7, 'lastDone': null},
        ],
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      };

  Future<Map<String, Object?>> _migrateLegacy() async {
    final state = fresh();
    final prefs = await SharedPreferences.getInstance();
    const recipeKey = 'rezept_app_recipes_v1';
    final legacyRecipes = prefs.getString(recipeKey);
    if (legacyRecipes != null) {
      // Fail without touching old storage if the old recipe data is corrupt.
      state['recipes'] = decodeRecipes(legacyRecipes)
          .map((recipe) => recipe.toJson()).toList();
    }

    // Migrate old per-week read-only household snapshots. Never invent history.
    final cacheKeys = prefs.getKeys()
        .where((key) => key.startsWith('rezept_household_cache_v1_')).toList()
      ..sort();
    final lots = <String, Map<String, dynamic>>{};
    final prepared = <String, Map<String, dynamic>>{};
    final plans = <String, Map<String, dynamic>>{};
    final manual = <String, Map<String, dynamic>>{};
    for (final key in cacheKeys) {
      final raw = prefs.getString(key);
      if (raw == null) continue;
      Map<String, dynamic> snapshot;
      try {
        snapshot = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {
        continue;
      }
      for (final p in rows(snapshot['pantry'])) {
        if (p['id'] is String) lots[p['id'] as String] = p;
      }
      for (final p in rows(snapshot['prepared'])) {
        if (p['id'] is String) prepared[p['id'] as String] = p;
      }
      for (final p in rows(snapshot['plans'])) {
        if (p['id'] is String) plans[p['id'] as String] = p;
      }
      for (final p in rows(snapshot['shopping'])) {
        if (p['manual'] == true && p['key'] is String) {
          final id = (p['key'] as String).replaceFirst(RegExp(r'^manual:'), '');
          manual[id] = {
            'id': id,
            'itemName': p['foodName'] ?? '',
            'amount': p['toBuy'] ?? 0,
            'unit': p['unit'] ?? 'g',
            'trackStock': true,
            'checked': p['checked'] == true,
          };
        }
      }
    }
    state['pantry'] = lots.values.toList();
    state['prepared'] = prepared.values.toList();
    state['plans'] = plans.values.toList();
    state['manualShopping'] = manual.values.toList();
    if (cacheKeys.isNotEmpty) {
      state['settings'] = {
        'legacyHouseholdCacheImported': true,
        'legacyHouseholdCacheIsSnapshot': true,
      };
    }
    return Map<String, Object?>.from(state);
  }

  static Map<String, dynamic> _copy(Map<String, Object?> map) =>
      Map<String, dynamic>.from(jsonDecode(jsonEncode(map)) as Map);

  Future<Map<String, dynamic>> read() async {
    final db = await _database;
    final value = await _record.get(db);
    if (value == null) throw StateError('Lokaler Datenbestand fehlt.');
    return _copy(value);
  }

  Future<T> update<T>(T Function(Map<String, dynamic> state) apply) async {
    final db = await _database;
    return db.transaction((transaction) async {
      final raw = await _record.get(transaction);
      if (raw == null) throw StateError('Lokaler Datenbestand fehlt.');
      final state = _copy(raw);
      final result = apply(state);
      state['updatedAt'] = DateTime.now().toUtc().toIso8601String();
      await _record.put(transaction, Map<String, Object?>.from(state));
      return result;
    });
  }

  Future<void> replace(Map<String, dynamic> replacement) async {
    if (replacement['schemaVersion'] != schemaVersion) {
      throw const FormatException('Nicht unterstützte Datenbankversion.');
    }
    final db = await _database;
    await db.transaction((transaction) async {
      await _record.put(transaction, Map<String, Object?>.from(
          _copy(Map<String, Object?>.from(replacement))));
    });
  }
}
