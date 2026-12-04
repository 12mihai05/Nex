import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../models/content.dart';
import '../models/people.dart';
import '../state/app_controller.dart';
import '../widgets/artwork.dart';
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
  List<FilmographyGenre> genreOptions = [];
  FilmographyGenre? genre;
  PersonSummary? coStar;
  String mediaType = 'any';
  String? next;
  int generation = 0;
  bool loading = false, failed = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load({bool more = false}) async {
    if (more && (loading || next == null)) return;
    final after = more ? next : null;
    final ticket = ++generation;
    setState(() {
      loading = true;
      failed = false;
      if (!more) {
        next = null;
        credits.clear();
      }
    });
    try {
      final result = await ref
          .read(nexApiClientProvider)
          .filmography(
            widget.id,
            mediaType: mediaType,
            genre: genre?.id,
            coStar: coStar?.id,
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
                  onPick: (person) => Navigator.pop(context, person),
                  autofocus: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || selected == null || selected.id == coStar?.id) return;
    coStar = selected;
    load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(person?.name ?? 'Filmography')),
    body: CustomScrollView(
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
                      'Filmography',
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
                      if (coStar case final active?)
                        InputChip(
                          avatar: const Icon(Icons.people_outline),
                          label: Text(
                            active.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: pickCoStar,
                          onDeleted: () {
                            coStar = null;
                            load();
                          },
                        )
                      else
                        ActionChip(
                          avatar: const Icon(Icons.people_outline),
                          label: const Text('Co-star'),
                          onPressed: pickCoStar,
                        ),
                    ],
                  ),
                  if (coStar != null && mediaType != 'movie')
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
                      coStar != null
                          ? 'No shared cast credits match these filters.'
                          : 'No cast credits match these filters.',
                    )
                  : next != null
                  ? OutlinedButton(
                      onPressed: () => load(more: true),
                      child: const Text('Load more'),
                    )
                  : null,
            ),
          ),
        ),
      ],
    ),
  );
}
