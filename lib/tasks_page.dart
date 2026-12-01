import 'package:flutter/material.dart';

import 'offline_store.dart';

class TasksPage extends StatefulWidget {
  const TasksPage({super.key});
  @override
  State<TasksPage> createState()=>_TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<Map<String,dynamic>>? _tasks;
  String? _error;
  @override
  void initState() {super.initState();_load();}
  Future<void> _load() async {
    try {
      final state=await OfflineStore.instance.read();
      if(mounted)setState(()=>_tasks=OfflineStore.rows(state['tasks']));
    } catch(e){if(mounted)setState(()=>_error='$e');}
  }
  Future<void> _addOrEdit([Map<String,dynamic>? original]) async {
    final title=TextEditingController(text:'${original?['title']??''}');
    final days=TextEditingController(text:'${original?['intervalDays']??4}');
    final result=await showDialog<Map<String,dynamic>>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(original==null?'Tätigkeit hinzufügen':'Tätigkeit bearbeiten'),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:title,decoration:const InputDecoration(labelText:'Tätigkeit')),
        const SizedBox(height:12),
        TextField(controller:days,keyboardType:TextInputType.number,
          decoration:const InputDecoration(labelText:'Alle ... Tage')),
      ]),actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Abbrechen')),
        FilledButton(onPressed:(){
          final interval=int.tryParse(days.text.trim());
          if(title.text.trim().isNotEmpty && interval!=null && interval>0 && interval<=3650){
            Navigator.pop(ctx,{'title':title.text.trim(),'intervalDays':interval});
          }
        },child:const Text('Speichern')),
      ]));
    title.dispose();days.dispose();
    if(result==null)return;
    await OfflineStore.instance.update((state){
      final tasks=OfflineStore.rows(state['tasks']);
      if(original==null){
        tasks.add({'id':OfflineStore.newId(),...result,'lastDone':null});
      } else {
        final index=tasks.indexWhere((x)=>x['id']==original['id']);
        if(index>=0)tasks[index].addAll(result);
      }
      state['tasks']=tasks;
    });
    await _load();
  }
  Future<void> _done(Map<String,dynamic> task) async {
    await OfflineStore.instance.update((state){
      final now=DateTime.now().toIso8601String();
      final tasks=OfflineStore.rows(state['tasks']);
      for(final item in tasks){if(item['id']==task['id'])item['lastDone']=now;}
      state['tasks']=tasks;
      state['journal']=[...OfflineStore.rows(state['journal']),
        {'id':OfflineStore.newId(),'kind':'task_done',
          'taskId':task['id'],'title':task['title'],'occurredAt':now}];
    });
    await _load();
  }
  String _due(Map<String,dynamic> task){
    final last=DateTime.tryParse('${task['lastDone']}');
    if(last==null)return 'Fällig';
    final due=DateTime(last.year,last.month,last.day).add(
      Duration(days:(task['intervalDays'] as num).toInt()));
    final today=DateTime.now();
    final difference=due.difference(DateTime(today.year,today.month,today.day)).inDays;
    if(difference<=0)return 'Fällig';
    return 'In $difference Tagen';
  }
  @override
  Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Haushaltsaufgaben')),
    floatingActionButton:FloatingActionButton(onPressed:()=>_addOrEdit(),
      tooltip:'Tätigkeit hinzufügen',child:const Icon(Icons.add)),
    body:_error!=null?Center(child:Text(_error!)):
      _tasks==null?const Center(child:CircularProgressIndicator()):
      ListView(padding:const EdgeInsets.fromLTRB(12,12,12,100),children:[
        for(final task in _tasks!)Card(child:ListTile(
          leading:IconButton(tooltip:'Erledigt',icon:const Icon(Icons.check_circle_outline),
            onPressed:()=>_done(task)),
          title:Text('${task['title']}'),
          subtitle:Text('Alle ${task['intervalDays']} Tage · ${_due(task)}'),
          trailing:IconButton(icon:const Icon(Icons.edit_outlined),
            tooltip:'Bearbeiten',onPressed:()=>_addOrEdit(task)),
        )),
      ]),
  );
}

class StatisticsPage extends StatefulWidget {
  const StatisticsPage({super.key});
  @override
  State<StatisticsPage> createState()=>_StatisticsPageState();
}
class _StatisticsPageState extends State<StatisticsPage> {
  Map<String,dynamic>? _state;
  @override
  void initState(){super.initState();_load();}
  Future<void> _load() async {
    final state=await OfflineStore.instance.read();
    if(mounted)setState(()=>_state=state);
  }
  Future<void> _budget() async {
    final current=Map<String,dynamic>.from(_state?['settings'] as Map? ?? {});
    final controller=TextEditingController(text:'${current['monthlyBudgetEuro']??''}');
    final amount=await showDialog<double>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('Monatsbudget'),
      content:TextField(controller:controller,keyboardType:
        const TextInputType.numberWithOptions(decimal:true),
        decoration:const InputDecoration(labelText:'Euro')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Abbrechen')),
        FilledButton(onPressed:(){
          final n=double.tryParse(controller.text.replaceAll(',','.'));
          if(n!=null && n.isFinite && n>=0)Navigator.pop(ctx,n);
        },child:const Text('Speichern'))]));
    controller.dispose();
    if(amount==null)return;
    await OfflineStore.instance.update((state){
      final settings=Map<String,dynamic>.from(state['settings'] as Map? ?? {});
      settings['monthlyBudgetEuro']=amount;
      state['settings']=settings;
    });
    await _load();
  }
  @override
  Widget build(BuildContext context){
    if(_state==null)return Scaffold(appBar:AppBar(title:const Text('Statistik')),
      body:const Center(child:CircularProgressIndicator()));
    final now=DateTime.now();
    final events=OfflineStore.rows(_state!['journal']).where((event){
      final date=DateTime.tryParse('${event['occurredAt']}');
      return date!=null && date.year>=2027;
    }).toList();
    final monthly=events.where((e){
      final date=DateTime.tryParse('${e['occurredAt']}');
      return date!=null && date.year==now.year && date.month==now.month;
    }).toList();
    final spending=monthly.where((e)=>e['kind']=='purchase' && e['price'] is num)
      .fold<double>(0,(sum,e)=>sum+(e['price'] as num).toDouble());
    final settings=Map<String,dynamic>.from(_state!['settings'] as Map? ?? {});
    final budget=(settings['monthlyBudgetEuro'] as num?)?.toDouble();
    final prices=events.where((e)=>e['kind']=='purchase' && e['price'] is num &&
        e['amount'] is num && (e['amount'] as num)>0 &&
        (e['store']?.toString().trim().isNotEmpty??false)).toList()
      ..sort((a,b)=>b['occurredAt'].toString().compareTo(a['occurredAt'].toString()));
    final latest=<String,Map<String,dynamic>>{};
    for(final e in prices){
      final key=e['foodName'].toString().trim().toLowerCase()+'|'+
        e['unit'].toString()+'|'+e['store'].toString().trim().toLowerCase();
      latest.putIfAbsent(key,()=>e);
    }
    final waste=<String,double>{};
    for(final e in events.where((e)=>e['kind']=='waste')){
      final key=e['foodName'].toString()+' · '+e['unit'].toString();
      waste[key]=(waste[key]??0)+(e['amount'] as num).toDouble();
    }
    return Scaffold(appBar:AppBar(title:const Text('Statistik')),
      body:ListView(padding:const EdgeInsets.all(14),children:[
        ListTile(title:const Text('Monatsbudget'),
          subtitle:Text(budget==null?'Nicht gesetzt':'${budget.toStringAsFixed(2)} €'),
          trailing:IconButton(onPressed:_budget,icon:const Icon(Icons.edit_outlined))),
        ListTile(title:const Text('Ausgaben im Monat'),
          trailing:Text('${spending.toStringAsFixed(2)} €')),
        ListTile(title:const Text('Einkaufsbuchungen ab 2027'),
          trailing:Text('${events.where((e)=>e['kind']=='purchase').length}')),
        ListTile(title:const Text('Verbrauchsbuchungen ab 2027'),
          trailing:Text('${events.where((e)=>e['kind']=='cooking'||e['kind']=='manual_consumption'||e['kind']=='eaten').length}')),
        if(budget!=null)ListTile(title:const Text('Budget verbleibend'),
          trailing:Text((budget-spending).toStringAsFixed(2)+' €')),
        ListTile(title:const Text('Alle Buchungen ab 2027'),trailing:Text(events.length.toString())),
        const Divider(),
        Text('Preisvergleich',style:Theme.of(context).textTheme.titleMedium),
        if(latest.isEmpty)const ListTile(title:Text('Keine Vergleichspreise')),
        for(final e in latest.values)ListTile(
          title:Text(e['foodName'].toString()),
          subtitle:Text(e['store'].toString()+' · '+e['occurredAt'].toString().substring(0,10)),
          trailing:Text(((e['price'] as num)/(e['amount'] as num)*
            (['g','ml'].contains(e['unit'])?1000:1)).toStringAsFixed(2)+' €/'+
            (e['unit']=='g'?'kg':e['unit']=='ml'?'l':e['unit'].toString()))),
        const Divider(),
        Text('Entsorgt',style:Theme.of(context).textTheme.titleMedium),
        for(final e in waste.entries)ListTile(title:Text(e.key),trailing:Text(e.value.toStringAsFixed(2))),
      ]));
  }
}