import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_controller.dart';
import '../widgets/content_card.dart';
import '../widgets/content_row.dart';
import '../widgets/skeleton.dart';
import '../widgets/nex_search_field.dart';
import '../widgets/people_search.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});
  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final input = TextEditingController();
  Timer? debounce;
  bool searching = false;
  bool peopleMode = false;
  String? searchError;
  int generation = 0;
  @override
  void dispose() {
    debounce?.cancel();
    input.dispose();
    super.dispose();
  }

  void changed(String value) {
    debounce?.cancel();
    final ticket = ++generation;
    // Clear/invalidate older controller requests immediately, not after debounce.
    ref.read(appControllerProvider.notifier).search('');
    setState(() {
      searching = value.trim().isNotEmpty;
      searchError = null;
    });
    if (value.trim().isEmpty) return;
    debounce = Timer(const Duration(milliseconds: 320), () async {
      await ref.read(appControllerProvider.notifier).search(value);
      if (mounted && ticket == generation) {
        setState(() {
          searching = false;
          searchError = ref.read(appControllerProvider).error;
        });
      }
    });
  }

  Future<void> loadMore() async {
    final ticket = generation;
    final error = await ref
        .read(appControllerProvider.notifier)
        .loadMoreSearch();
    if (error != null && mounted && ticket == generation) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Search')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('Titles'),
                  selected: !peopleMode,
                  onSelected: (_) => setState(() => peopleMode = false),
                ),
                ChoiceChip(
                  label: const Text('People'),
                  selected: peopleMode,
                  onSelected: (_) => setState(() => peopleMode = true),
                ),
              ],
            ),
          ),
          if (peopleMode)
            const Expanded(child: PeopleSearch())
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: NexSearchField(
                controller: input,
                autofocus: true,
                onChanged: changed,
                hintText: 'Search movies and series by title',
              ),
            ),
            if (searching)
              const Expanded(child: PosterSkeletons())
            else if (state.searchResults.isEmpty || searchError != null)
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.manage_search, size: 42),
                        const SizedBox(height: 14),
                        Text(
                          searchError ??
                              (input.text.isEmpty
                                  ? 'Find a movie or series.'
                                  : state.searchHasMore
                                  ? 'No titles on this page.'
                                  : 'No titles found. Try another spelling.'),
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Search checks all providers in your country. For moods, story ideas or time limits, ask Nex in Chat.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.all(16),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 180,
                    childAspectRatio: ContentCard.gridAspectRatio,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 18,
                  ),
                  itemCount: state.searchResults.length,
                  itemBuilder: (_, index) => ContentCard(
                    item: state.searchResults[index],
                    width: 160,
                    onLongPress: () => showQuickActions(
                      context,
                      ref,
                      state.searchResults[index],
                    ),
                  ),
                ),
              ),
            if (!searching && searchError == null && state.searchHasMore)
              Padding(
                padding: const EdgeInsets.all(8),
                child: OutlinedButton(
                  onPressed: state.searchLoadingMore ? null : loadMore,
                  child: Text(
                    state.searchLoadingMore ? 'Loading more…' : 'Load more',
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
