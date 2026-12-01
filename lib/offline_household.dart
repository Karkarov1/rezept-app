import 'dart:math';

import 'offline_store.dart';
import 'recipe.dart';

/// Local replacement for all household API endpoints. No network calls.
/// Each operation is committed atomically to the local database.
class LocalHouseholdApi {
  final OfflineStore _storage = OfflineStore.instance;

  static String _now() => DateTime.now().toUtc().toIso8601String();
  static String _key(String name, String unit) =>
      '${name.trim().toLowerCase()}|${unit.trim()}';
  static double _num(Object? n) => n is num ? n.toDouble() : 0;
  static List<Map<String, dynamic>> _rows(Object? v) => OfflineStore.rows(v);
  static List<Map<String, dynamic>> _collection(Map<String, dynamic> state, String key) {
    final rows = _rows(state[key]);
    state[key] = rows;
    return rows;
  }
  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4,'0')}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
  static String _unit(String value) => value == 'Stk.' ? 'pcs' : value;
  static String _title(List<Map<String, dynamic>> recipes, String id) {
    for (final recipe in recipes) {
      if (recipe['id'] == id) return '${recipe['title']}';
    }
    return 'Unbekanntes Rezept';
  }

  static List<Map<String, dynamic>> shopping(Map<String, dynamic> state, String weekStart) {
    final recipes = _rows(state['recipes']);
    final plans = _rows(state['plans']);
    final pantry = _rows(state['pantry']);
    final manual = _rows(state['manualShopping']);
    final checked = Map<String, dynamic>.from(state['checkedShopping'] as Map? ?? {});
    final begin = DateTime.parse(weekStart);
    final end = begin.add(const Duration(days:7));
    final needed = <String, Map<String, dynamic>>{};
    for (final plan in plans) {
      final day = DateTime.tryParse('${plan['plannedOn']}');
      if (day == null || day.isBefore(begin) || !day.isBefore(end) ||
          plan['status'] != 'planned' || plan['source'] == 'prepared') continue;
      for (final recipe in recipes) {
        if (recipe['id'] != plan['recipeId']) continue;
        final basePortions = _num(recipe['basePortions']);
        if (basePortions <= 0) continue;
        for (final ingredient in _rows(recipe['ingredients'])) {
          final name = '${ingredient['foodName']}'.trim();
          final unit = _unit('${ingredient['unit'] ?? 'g'}');
          final key = _key(name, unit);
          final quantity = _num(ingredient['amount']) * _num(plan['portions']) / basePortions;
          if (name.isEmpty || quantity <= 0) continue;
          needed.putIfAbsent(key, () => {'foodName':name,'unit':unit,'needed':0.0});
          needed[key]!['needed'] = _num(needed[key]!['needed']) + quantity;
        }
      }
    }
    // Keep a minimum reserve after the planned meals have been cooked.
    final rules = _rows((state['settings'] as Map?)?['minimumStocks']);
    for (final rule in rules) {
      final name = rule['foodName'] as String;
      final unit = rule['unit'] as String;
      final key = _key(name, unit);
      needed.putIfAbsent(key, () => {'foodName':name,'unit':unit,'needed':0.0});
      needed[key]!['needed'] = _num(needed[key]!['needed']) + _num(rule['amount']);
    }
    final result = <Map<String, dynamic>>[];
    for (final entry in needed.entries) {
      final wanted = _num(entry.value['needed']);
      final stock = pantry.where((p) =>
          _key('${p['foodName']}', '${p['unit']}') == entry.key)
          .fold<double>(0, (total, p) => total + _num(p['quantity']));
      final toBuy = max(0.0, wanted - stock);
      if (toBuy <= 0.000001) continue;
      final itemKey = 'auto:$weekStart:${entry.key}';
      result.add({...entry.value,'key':itemKey,'toBuy':toBuy,
        'inStock':stock,'stockKnown':true,'manual':false,
        'trackStock':true,'checked':checked[itemKey] == true});
    }
    for (final item in manual) {
      final key = 'manual:${item['id']}';
      result.add({'key':key,'foodName':item['itemName'],
        'unit':item['unit'] ?? 'pcs','toBuy':_num(item['amount']),
        'needed':_num(item['amount']),'inStock':0,'stockKnown':true,
        'manual':true,'trackStock':item['trackStock'] != false,
        'checked':item['checked'] == true});
    }
    return result;
  }

  Future<Map<String, dynamic>> householdGet(String path) async {
    final state = await _storage.read();
    final week = Uri.parse('http://offline/$path').queryParameters['weekStart'] ??
        _date(DateTime.now());
    final start = DateTime.parse(week);
    final end = start.add(const Duration(days:7));
    final recipes = _rows(state['recipes']);
    final plans = _rows(state['plans']).where((plan) {
      final day = DateTime.tryParse('${plan['plannedOn']}');
      return day != null && !day.isBefore(start) && day.isBefore(end);
    }).map((plan) => {...plan,
      'recipeTitle':_title(recipes,'${plan['recipeId']}')}).toList()
      ..sort((a,b) => '${a['plannedOn']}'.compareTo('${b['plannedOn']}'));
    final prepared = _rows(state['prepared']).where((p) => _num(p['portions']) > 0)
        .map((batch) => {...batch,
          'recipeTitle':_title(recipes,'${batch['recipeId']}')}).toList();
    return {'plans':plans,
      'pantry':_rows(state['pantry']).where((p)=>_num(p['quantity'])>0).toList(),
      'prepared':prepared,'shopping':shopping(state,week),
      'minimumStocks':_rows((state['settings'] as Map?)?['minimumStocks']),
      'journalCount':_rows(state['journal']).length};
  }

  Future<Map<String, dynamic>> householdPost(String path, Map<String, dynamic> data) =>
      _storage.update((state) {
    final operationId = data['operationId'] as String?;
    final operations = Map<String,dynamic>.from(state['operations'] as Map? ?? {});
    if (operationId != null && operations[operationId] == true) {
      return {'ok':true,'duplicate':true};
    }
    final now = _now();
    final journal = _collection(state,'journal');
    void event(String kind, Map<String,dynamic> fields) => journal.add({
      'id':OfflineStore.newId(),'kind':kind,'occurredAt':now,...fields});
    void receive(Map<String,dynamic> line, String kind) {
      final qty = _num(line['amount']);
      final name = '${line['foodName'] ?? ''}'.trim();
      final unit = _unit('${line['unit'] ?? 'g'}');
      if (name.isEmpty || !qty.isFinite || qty <= 0) {
        throw const FormatException('Ungültiger Lebensmittelzugang.');
      }
      _collection(state,'pantry').add({'id':OfflineStore.newId(),
        'foodName':name,'unit':unit,'quantity':qty,
        'location':line['location'] ?? 'Vorrat',
        'expiresOn':line['expiresOn']});
      event(kind,{'foodName':name,'amount':qty,'unit':unit,
        'store':line['store'],'price':line['price'],
        'location':line['location']});
    }
    switch (path) {
      case 'plans':
        final date = DateTime.tryParse('${data['plannedOn']}');
        final portions = _num(data['portions']);
        if (date == null || portions <= 0 || !portions.isFinite ||
            !_rows(state['recipes']).any((r)=>r['id']==data['recipeId'])) {
          throw const FormatException('Ungültige Mahlzeitenplanung.');
        }
        _collection(state,'plans').add({'id':OfflineStore.newId(),
          'plannedOn':data['plannedOn'],'mealType':data['mealType'] ?? 'Mittagessen',
          'recipeId':data['recipeId'],'portions':portions.toInt(),
          'source':data['source'] ?? 'cook','status':'planned'});
        break;
      case 'shopping/manual':
        final amount = _num(data['amount']);
        if ('${data['itemName'] ?? ''}'.trim().isEmpty || amount <= 0 || !amount.isFinite) {
          throw const FormatException('Artikel und Menge erforderlich.');
        }
        _collection(state,'manualShopping').add({'id':OfflineStore.newId(),
          'itemName':'${data['itemName']}'.trim(),'unit':data['unit'] ?? 'pcs',
          'amount':amount,'trackStock':data['trackStock'] == true,'checked':false});
        break;
      case 'pantry/receive':
        for (final line in _rows(data['lines'])) receive(line,'inventory_in');
        break;
      case 'purchases/confirm':
        final keys = (data['checkedItemKeys'] as List? ?? []).cast<String>();
        if (keys.isEmpty) throw const FormatException('Keine Einkäufe ausgewählt.');
        final items = shopping(state,'${data['weekStart']}');
        final selected = items.where((i)=>keys.contains(i['key']) && i['checked']==true).toList();
        if (selected.length != keys.length) {
          throw StateError('Einkaufsliste wurde verändert. Erneut überprüfen.');
        }
        final location = data['location'] ?? 'Vorrat';
        for (final item in selected) {
          if (item['trackStock'] != false) {
            receive({'foodName':item['foodName'],'unit':item['unit'],
              'amount':item['toBuy'],'location':location,
              'store':data['store'],
              'price':(data['prices'] as Map?)?[item['key']]},'purchase');
          } else {
            event('purchase',{'foodName':item['foodName'],
              'amount':item['toBuy'],'unit':item['unit'],
              'store':data['store'],
                'price':(data['prices'] as Map?)?[item['key']],
                'trackStock':false});
          }
        }
        final ids = selected.where((item)=>item['manual']==true)
            .map((item)=>'${item['key']}'.substring(7)).toSet();
        _collection(state,'manualShopping').removeWhere((m)=>ids.contains(m['id']));
        final checked=Map<String,dynamic>.from(state['checkedShopping'] as Map? ?? {});
        for (final key in keys) checked.remove(key);
        state['checkedShopping']=checked;
        break;
      case 'minimum/set':
        final name = (data['foodName'] as String? ?? '').trim();
        final unit = data['unit'] as String? ?? '';
        final amount = data['amount'];
        if (name.isEmpty || !['g','ml','pcs'].contains(unit) ||
            amount is! num || !amount.isFinite || amount < 0) {
          throw const FormatException('Ungültiger Mindestbestand.');
        }
        final settings = Map<String,dynamic>.from(state['settings'] as Map? ?? {});
        final rules = _rows(settings['minimumStocks']);
        rules.removeWhere((r)=>_key(r['foodName'] as String,r['unit'] as String)==_key(name,unit));
        if (amount > 0) rules.add({'foodName':name,'unit':unit,'amount':amount});
        settings['minimumStocks']=rules;
        state['settings']=settings;
        break;
      case 'pantry/adjust':
        final lots = _collection(state,'pantry');
        final index = lots.indexWhere((lot)=>lot['id']==data['lotId']);
        if (index < 0) throw StateError('Vorratsposition fehlt.');
        final lot = lots[index];
        final delta = _num(data['delta']);
        if (!delta.isFinite || delta == 0 || _num(lot['quantity'])+delta < -0.000001) {
          throw const FormatException('Ungültige Bestandsänderung.');
        }
        lot['quantity']=max(0,_num(lot['quantity'])+delta);
        event(delta>0?'adjustment_in':(data['reason']=='waste'?'waste':'manual_consumption'),
          {'foodName':lot['foodName'],'unit':lot['unit'],
            'amount':delta.abs(),'location':lot['location']});
        break;
      case 'cooking/complete':
        final plans = _collection(state,'plans');
        final planIndex = plans.indexWhere((p)=>p['id']==data['planId']);
        if (planIndex < 0) throw StateError('Planung fehlt.');
        final plan = plans[planIndex];
        if (plan['status']!='planned' || plan['source']=='prepared') {
          throw StateError('Diese Mahlzeit wurde bereits gekocht.');
        }
        final recipe = _rows(state['recipes']).firstWhere(
            (r)=>r['id']==plan['recipeId'],orElse:()=>{});
        if (recipe.isEmpty) throw StateError('Rezept fehlt.');
        final portions = _num(plan['portions']);
        final base = _num(recipe['basePortions']);
        if (base<=0) throw const FormatException('Ungültige Grundportionen.');
        final needs=<String,double>{};
        for (final ingredient in _rows(recipe['ingredients'])) {
          final key=_key('${ingredient['foodName']}',_unit('${ingredient['unit']}'));
          needs[key]=(needs[key]??0)+_num(ingredient['amount'])*portions/base;
        }
        final lots=_collection(state,'pantry');
        // Validate ALL ingredients before changing a single quantity.
        for (final entry in needs.entries) {
          final have=lots.where((lot)=>_key('${lot['foodName']}','${lot['unit']}')==entry.key)
              .fold<double>(0,(sum,lot)=>sum+_num(lot['quantity']));
          if (have+0.000001<entry.value) throw StateError('Zu wenig Vorrat: ${entry.key}');
        }
        for (final entry in needs.entries) {
          var remaining=entry.value;
          final eligible=lots.where((lot)=>_key('${lot['foodName']}','${lot['unit']}')==entry.key)
              .toList()
            ..sort((a,b)=>'${a['expiresOn']??'9999'}'.compareTo('${b['expiresOn']??'9999'}'));
          for (final lot in eligible) {
            if (remaining<=0.000001) break;
            final taken=min(remaining,_num(lot['quantity']));
            if (taken<=0) continue;
            lot['quantity']=max(0,_num(lot['quantity'])-taken);
            remaining-=taken;
            event('cooking',{'foodName':lot['foodName'],'unit':lot['unit'],
              'amount':taken,'recipeId':recipe['id']});
          }
        }
        plans[planIndex]['status']='cooked';
        _collection(state,'prepared').add({'id':OfflineStore.newId(),
          'recipeId':recipe['id'],'portions':portions.toInt(),
          'location':data['location']??'Kühlschrank','expiresOn':data['expiresOn']});
        break;
      case 'prepared/eat':
        final batches=_collection(state,'prepared');
        final i=batches.indexWhere((b)=>b['id']==data['batchId']);
        final n=_num(data['portions']);
        if (i<0 || n<=0 || n>_num(batches[i]['portions'])) {
          throw const FormatException('Ungültige Portionen.');
        }
        batches[i]['portions']=_num(batches[i]['portions'])-n;
        event('eaten',{'recipeId':batches[i]['recipeId'],'portions':n});
        break;
      case 'prepared/move':
        final batches=_collection(state,'prepared');
        final i=batches.indexWhere((b)=>b['id']==data['batchId']);
        final n=_num(data['portions']);
        if (i<0 || n<=0 || n>_num(batches[i]['portions'])) {
          throw const FormatException('Ungültige Portionen.');
        }
        final original=batches[i];
        original['portions']=_num(original['portions'])-n;
        batches.add({...original,'id':OfflineStore.newId(),
          'portions':n.toInt(),'location':data['location']});
        event('move',{'recipeId':original['recipeId'],
          'portions':n,'location':data['location']});
        break;
      default:
        throw UnsupportedError('Unbekannter lokaler Vorgang: $path');
    }
    state['journal']=journal;
    if (operationId!=null) {
      operations[operationId]=true;
      state['operations']=operations;
    }
    return {'ok':true};
  });

  Future<Map<String,dynamic>> householdPut(String path, Map<String,dynamic> data) =>
      _storage.update((state) {
    if (path!='shopping/check') throw UnsupportedError(path);
    final key='${data['itemKey']}';
    if (key.startsWith('manual:')) {
      final id=key.substring(7);
      for (final item in _collection(state,'manualShopping')) {
        if (item['id']==id) item['checked']=data['checked']==true;
      }
    } else {
      final checked=Map<String,dynamic>.from(state['checkedShopping'] as Map? ?? {});
      checked[key]=data['checked']==true;
      state['checkedShopping']=checked;
    }
    return {'ok':true};
  });

  Future<void> householdDelete(String path) async {
    await _storage.update((state) {
      if (path.startsWith('plans/')) {
        final id=path.substring(6);
        _collection(state,'plans').removeWhere((plan)=>
            plan['id']==id && plan['status']=='planned');
      } else if (path.startsWith('shopping/manual/')) {
        final id=path.substring('shopping/manual/'.length);
        _collection(state,'manualShopping').removeWhere((item)=>item['id']==id);
      } else {
        throw UnsupportedError(path);
      }
    });
  }
}