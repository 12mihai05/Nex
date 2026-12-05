import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../models/content.dart';
import '../models/people.dart';
import '../state/app_controller.dart';
import '../widgets/artwork.dart';
import '../widgets/nex_search_field.dart';
import '../widgets/people_search.dart';
import '../widgets/person_portrait.dart';

class PersonFilmographyScreen extends ConsumerStatefulWidget {
  const PersonFilmographyScreen({super.key, required this.id, this.preview});

  final int id;
  final PersonSummary? preview;

  @override
  ConsumerState<PersonFilmographyScreen> createState() =>
      _PersonFilmographyScreenState();
}

class _PersonFilmographyScreenState
    extends ConsumerState<PersonFilmographyScreen> {
  late PersonSummary? person = widget.preview;
  final credits = <FilmographyCredit>[];
  final scroll = ScrollController();
  final search = TextEditingController();
  final coStars = <PersonSummary>[];
  Timer? debounce;
  String query = '';
  List<FilmographyGenre> genreOptions = [];
  FilmographyGenre? genre;
  String mediaType = 'any';
  String? next;
  int generation = 0;
  bool loading = false, failed = false;

  @override
  void initState() {
    super.initState();
    scroll.addListener(prefetch);
    load();
  }

  @override
  void dispose() {
    debounce?.cancel();
    scroll.dispose();
    search.dispose();
    super.dispose();
  }

  void prefetch() {
    if (loading || failed || next == null || !scroll.hasClients) return;
    if (scroll.position.extentAfter < scroll.position.viewportDimension) {
      load(more: true);
    }
  }

  void resetResults() {
    loading = true;
    failed = false;
    next = null;
    credits.clear();
  }

  void searchChanged(String value) {
    final term = value.trim();
    if (query == term) return;
    query = term;
    debounce?.cancel();
    generation++;
    setState(resetResults);
    if (term.isEmpty) {
      load();
    } else {
      debounce = Timer(const Duration(milliseconds: 300), () => load());
    }
  }

  Future<void> load({bool more = false}) async {
    if (more && (loading || next == null)) return;
    debounce?.cancel();
    final after = more ? next : null;
    final ticket = ++generation;
    setState(() {
      if (more) {
        loading = true;
        failed = false;
      } else {
        resetResults();
      }
    });
    try {
      final result = await ref
          .read(nexApiClientProvider)
          .filmography(
            widget.id,
            mediaType: mediaType,
            genre: genre?.id,
            coStars: coStars.map((person) => person.id),
            query: query,
            after: after,
          );
      if (!mounted || ticket != generation) return;
      setState(() {
        person = result.person;
        genreOptions = result.genres;
        final known = credits.map((credit) => credit.item.key).toSet();
        credits.addAll(
          result.credits.where((credit) => known.add(credit.item.key)),
        );
        next = result.next == after ? null : result.next;
        loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ticket == generation) prefetch();
      });
    } catch (_) {
      if (!mounted || ticket != generation) return;
      setState(() {
        loading = false;
        failed = true;
      });
    }
  }

  void selectType(String type) {
    if (type == mediaType) return;
    mediaType = type;
    load();
  }

  Future<void> pickGenre() async {
    final selected = await showModalBottomSheet<FilmographyGenre>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        children: [
          for (final option in genreOptions)
            ListTile(
              title: Text(option.name),
              selected: option.id == genre?.id,
              onTap: () => Navigator.pop(context, option),
            ),
        ],
      ),
    );
    if (!mounted || selected == null || selected.id == genre?.id) return;
    genre = selected;
    load();
  }

  Future<void> pickCoStar() async {
    final selected = await showModalBottomSheet<PersonSummary>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: .88,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            children: [
              Text(
                'Choose a co-star',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Expanded(
                child: PeopleSearch(
                  excludedId: widget.id,
                  excludedIds: coStars.map((person) => person.id).toSet(),
                  onPick: (person) => Navigator.pop(context, person),
                  autofocus: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || selected == null) return;
    coStars.add(selected);
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Filmography')),
    body: CustomScrollView(
      controller: scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (person case final actor?)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: Row(
                children: [
                  SizedBox(
                    width: 56,
                    height: 67,
                    child: PersonPortrait(url: actor.profileUrl),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      actor.name,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (person != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: NexSearchField(
                      controller: search,
                      onChanged: searchChanged,
                      hintText: 'Search filmography',
                      maxLength: 120,
                    ),
                  ),
                  Wrap(
                    spacing: 7,
                    runSpacing: 4,
                    children: [
                      for (final (type, label) in [
                        ('any', 'All titles'),
                        ('movie', 'Movies'),
                        ('series', 'Series'),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: mediaType == type,
                          onSelected: (_) => selectType(type),
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 7,
                    runSpacing: 4,
                    children: [
                      if (genre case final active?)
                        InputChip(
                          label: Text(active.name),
                          onPressed: genreOptions.isEmpty || loading
                              ? null
                              : pickGenre,
                          onDeleted: () {
                            genre = null;
                            load();
                          },
                        )
                      else
                        ActionChip(
                          avatar: const Icon(Icons.filter_list),
                          label: const Text('Genre'),
                          onPressed: genreOptions.isEmpty || loading
                              ? null
                              : pickGenre,
                        ),
                      for (final active in coStars)
                        InputChip(
                          avatar: const Icon(Icons.people_outline),
                          label: Text(
                            active.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onDeleted: () {
                            coStars.remove(active);
                            load();
                          },
                        ),
                      ActionChip(
                        avatar: const Icon(Icons.person_add_outlined),
                        label: Text(
                          coStars.isEmpty ? 'Co-star' : 'Add co-star',
                        ),
                        onPressed: pickCoStar,
                      ),
                    ],
                  ),
                  if (coStars.isNotEmpty && mediaType != 'movie')
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Shared series credits apply to the series as a whole.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              ),
            ),
          ),
        SliverList.builder(
          itemCount: credits.length,
          itemBuilder: (_, index) {
            final credit = credits[index];
            final item = credit.item;
            final details = [
              item.mediaType == MediaType.movie ? 'Movie' : 'Series',
              if (item.year != null) '${item.year}',
              ...credit.characters,
            ];
            return ListTile(
              key: ValueKey(item.key),
              leading: SizedBox(
                width: 39,
                height: 56,
                child: Artwork(url: item.posterUrl, borderRadius: 6),
              ),
              title: Text(item.title),
              subtitle: Text(details.join(' · ')),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  context.push('/title/${item.mediaType.name}/${item.id}'),
            );
          },
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 26),
            child: Center(
              child: loading
                  ? const CircularProgressIndicator()
                  : failed
                  ? Column(
                      children: [
                        const Text('Filmography could not be loaded.'),
                        TextButton(
                          onPressed: () => load(more: next != null),
                          child: const Text('Retry'),
                        ),
                      ],
                    )
                  : credits.isEmpty
                  ? Text(
                      coStars.isNotEmpty
                          ? 'No shared cast credits match these filters.'
                          : 'No cast credits match these filters.',
                    )
                  : null,
            ),
          ),
        ),
      ],
    ),
  );
}
