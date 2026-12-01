import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rezept_app/offline_store.dart';
import 'package:rezept_app/offline_household.dart';
import 'package:rezept_app/full_backup.dart';
import 'package:rezept_app/backup.dart';
import 'package:rezept_app/recipe.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  final storage = OfflineStore.instance;
  final service = LocalHouseholdApi();

  setUp(() async {
    await storage.replace(OfflineStore.fresh());
  });

  test('full ZIP backup round trip includes every local collection', () async {
    await storage.update((state) {
      state['tasks'] = [{'id':'a','title':'Staubsaugen',
        'intervalDays':4,'lastDone':null}];
      state['journal'] = [{'id':'b','kind':'purchase','amount':2,
        'occurredAt':'2027-01-02T00:00:00Z'}];
      state['settings'] = {'monthlyBudgetEuro':200};
    });
    final before=await storage.read();
    final bytes=FullBackup.create(before,at:DateTime.utc(2027,1,1));
    final candidate=FullBackup.parse(bytes);
    expect(candidate.recipesOnly,false);
    expect(candidate.data,before);
    expect(candidate.journalCount,1);
    await storage.replace(candidate.data);
    expect(await storage.read(),before);
  });

  test('old recipe JSON is read as recipes-only backup', () {
    final json=encodeRecipeBackup([Recipe.schinkenKaeseToast]);
    final candidate=FullBackup.parse(utf8.encode(json));
    expect(candidate.recipesOnly,true);
    expect(candidate.recipeCount,1);
  });

  test('offline cooking debits the pantry exactly once', () async {
    await service.householdPost('pantry/receive',{
      'operationId':'receive-1','lines':[
        {'foodName':'Toastbrot','amount':200,'unit':'g'},
        {'foodName':'Gouda','amount':100,'unit':'g'},
        {'foodName':'Toastschinken','amount':100,'unit':'g'},
      ],
    });
    await service.householdPost('plans',{
      'plannedOn':'2027-01-04','recipeId':Recipe.schinkenKaeseToast.id,
      'portions':1,'mealType':'Mittagessen','source':'cook',
    });
    final snapshot=await service.householdGet('bootstrap?weekStart=2027-01-04');
    final plan=OfflineStore.rows(snapshot['plans']).single;
    await service.householdPost('cooking/complete',{
      'operationId':'cook-1','planId':plan['id'],
    });
    final after=await storage.read();
    final amounts={for(final p in OfflineStore.rows(after['pantry']))
      (p['foodName'] as String): (p['quantity'] as num).toDouble()};
    expect(amounts['Toastbrot'],50);
    expect(amounts['Gouda'],20);
    expect(amounts['Toastschinken'],30);
    final beforeRepeat=OfflineStore.rows(after['journal']).length;
    await service.householdPost('cooking/complete',{
      'operationId':'cook-1','planId':plan['id'],
    });
    final repeated=await storage.read();
    expect(OfflineStore.rows(repeated['journal']).length,beforeRepeat);
    expect(OfflineStore.rows(repeated['prepared']).length,1);
  });

  test('manual non-food shopping purchase does not add stock', () async {
    await service.householdPost('shopping/manual',{
      'itemName':'Batterien','amount':2,'unit':'pcs','trackStock':false,
    });
    var snapshot=await service.householdGet('bootstrap?weekStart=2027-01-04');
    final item=OfflineStore.rows(snapshot['shopping']).single;
    await service.householdPut('shopping/check',{
      'itemKey':item['key'],'checked':true,
    });
    await service.householdPost('purchases/confirm',{
      'operationId':'shop-1','weekStart':'2027-01-04',
      'checkedItemKeys':[item['key']],'store':'Drogerie',
      'prices':{item['key']:4.99},
    });
    final state=await storage.read();
    expect(OfflineStore.rows(state['pantry']),isEmpty);
    expect(OfflineStore.rows(state['manualShopping']),isEmpty);
    final purchase=OfflineStore.rows(state['journal']).single;
    expect(purchase['price'],4.99);
    expect(purchase['store'],'Drogerie');
  });

  test('minimum stock creates suggestion and disappears when stocked', () async {
    await service.householdPost('minimum/set',{
      'foodName':'Reis','unit':'g','amount':500,
    });
    var snapshot=await service.householdGet('bootstrap?weekStart=2027-01-04');
    expect(OfflineStore.rows(snapshot['shopping']).single['toBuy'],500);
    await service.householdPost('pantry/receive',{'lines':[
      {'foodName':'Reis','unit':'g','amount':200},
    ]});
    snapshot=await service.householdGet('bootstrap?weekStart=2027-01-04');
    expect(OfflineStore.rows(snapshot['shopping']).single['toBuy'],300);
    await service.householdPost('pantry/receive',{'lines':[
      {'foodName':'Reis','unit':'g','amount':300},
    ]});
    snapshot=await service.householdGet('bootstrap?weekStart=2027-01-04');
    expect(OfflineStore.rows(snapshot['shopping']),isEmpty);
  });

  test('disposal is separate from consumption and cannot overdraw stock', () async {
    await service.householdPost('pantry/receive',{'lines':[
      {'foodName':'Milch','unit':'ml','amount':1000},
    ]});
    final before=await storage.read();
    final id=OfflineStore.rows(before['pantry']).single['id'];
    await service.householdPost('pantry/adjust',{
      'lotId':id,'delta':-250,'reason':'waste','operationId':'waste1',
    });
    await service.householdPost('pantry/adjust',{
      'lotId':id,'delta':-250,'reason':'waste','operationId':'waste1',
    });
    final after=await storage.read();
    expect(OfflineStore.rows(after['pantry']).single['quantity'],750);
    expect(OfflineStore.rows(after['journal']).where((e)=>e['kind']=='waste').length,1);
    await expectLater(service.householdPost('pantry/adjust',{
      'lotId':id,'delta':-1000,'reason':'waste',
    }),throwsFormatException);
  });
}