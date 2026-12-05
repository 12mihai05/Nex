import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../models/people.dart';
import '../state/app_controller.dart';
import 'nex_search_field.dart';
import 'person_portrait.dart';

class PeopleSearch extends ConsumerStatefulWidget {
  const PeopleSearch({
    super.key,
    this.onPick,
    this.excludedId,
    this.excludedIds = const {},
    this.autofocus = true,
  });

  final ValueChanged<PersonSummary>? onPick;
  final int? excludedId;
  final Set<int> excludedIds;
  final bool autofocus;

  @override
  ConsumerState<PeopleSearch> createState() => _PeopleSearchState();
}

class _PeopleSearchState extends ConsumerState<PeopleSearch> {
  final input = TextEditingController();
  Timer? debounce;
  int generation = 0, nextPage = 1;
  bool loading = false, failed = false, hasMore = false;
  List<PersonSummary> results = [];

  @override
  void dispose() {
    debounce?.cancel();
    input.dispose();
    super.dispose();
  }

  void search(String value) {
    debounce?.cancel();
    final query = value.trim();
    final ticket = ++generation;
    final signedIn = !ref.read(appControllerProvider).demoMode;
    setState(() {
      results = [];
      nextPage = 1;
      hasMore = false;
      failed = false;
      loading = signedIn && query.length >= 2 && query.length <= 120;
    });
    if (!loading) return;
    debounce = Timer(
      const Duration(milliseconds: 320),
      () => fetch(query, ticket),
    );
  }

  Future<void> fetch(String query, int ticket) async {
    try {
      final response = await ref
          .read(nexApiClientProvider)
          .searchPeople(query, page: nextPage);
      if (!mounted || ticket != generation) return;
      setState(() {
        final known = {
          widget.excludedId,
          ...widget.excludedIds,
          ...results.map((person) => person.id),
        };
        results.addAll(response.people.where((person) => known.add(person.id)));
        nextPage++;
        hasMore = response.hasMore;
        loading = false;
      });
    } catch (_) {
      if (!mounted || ticket != generation) return;
      setState(() {
        failed = true;
        loading = false;
      });
    }
  }

  void loadMore() {
    if (loading || !hasMore) return;
    setState(() {
      loading = true;
      failed = false;
    });
    fetch(input.text.trim(), generation);
  }

  @override
  Widget build(BuildContext context) {
    final demo = ref.watch(
      appControllerProvider.select((state) => state.demoMode),
    );
    final query = input.text.trim();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: NexSearchField(
            controller: input,
            autofocus: widget.autofocus,
            onChanged: search,
            hintText: 'Search people by name',
          ),
        ),
        Expanded(
          child: demo || (results.isEmpty && !hasMore)
              ? ListView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 16,
                  ),
                  children: [
                    if (loading)
                      const Center(child: CircularProgressIndicator())
                    else
                      Text(
                        demo
                            ? 'Sign in to search for people.'
                            : failed
                            ? 'People search could not be completed.'
                            : query.length < 2
                            ? 'Enter a name to find cast and crew.'
                            : query.length > 120
                            ? 'Use a name under 120 characters.'
                            : 'No people found. Try another spelling.',
                        textAlign: TextAlign.center,
                      ),
                    if (!demo && failed)
                      Center(
                        child: TextButton(
                          onPressed: () => search(input.text),
                          child: const Text('Retry'),
                        ),
                      ),
                  ],
                )
              : ListView.builder(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.only(bottom: 12),
                  itemCount: results.length + (hasMore ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index == results.length) {
                      return Center(
                        child: TextButton(
                          onPressed: loading ? null : loadMore,
                          child: Text(
                            loading
                                ? 'Loading people…'
                                : failed
                                ? 'Retry more people'
                                : 'Load more people',
                          ),
                        ),
                      );
                    }
                    final person = results[index];
                    final detail = [
                      if (person.department?.isNotEmpty ?? false)
                        person.department!,
                      ...person.knownFor,
                    ].join(' · ');
                    return ListTile(
                      key: ValueKey(person.id),
                      leading: SizedBox(
                        width: 44,
                        height: 52,
                        child: PersonPortrait(url: person.profileUrl),
                      ),
                      title: Text(person.name),
                      subtitle: detail.isEmpty ? null : Text(detail),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        FocusScope.of(context).unfocus();
                        final pick = widget.onPick;
                        if (pick != null) {
                          pick(person);
                        } else {
                          context.push('/person/${person.id}', extra: person);
                        }
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}
