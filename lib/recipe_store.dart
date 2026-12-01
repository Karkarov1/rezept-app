import 'offline_store.dart';
import 'recipe.dart';

/// Recipes share the same local transaction database as household data.
/// The first opening imports old SharedPreferences recipes without deleting them.
class RecipeStore {
  final OfflineStore _storage = OfflineStore.instance;

  Future<List<Recipe>> load() async {
    final state = await _storage.read();
    return OfflineStore.rows(state['recipes'])
        .map((item) => Recipe.fromJson(item)).toList();
  }

  Future<void> save(List<Recipe> recipes) async {
    await _storage.update((state) {
      state['recipes'] = recipes.map((recipe) => recipe.toJson()).toList();
    });
  }
}
