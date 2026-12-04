import 'content.dart';

class PersonSummary {
  const PersonSummary({
    required this.id,
    required this.name,
    this.profileUrl,
    this.department,
    this.knownFor = const [],
  });

  final int id;
  final String name;
  final String? profileUrl, department;
  final List<String> knownFor;

  factory PersonSummary.fromJson(Map<String, dynamic> json) => PersonSummary(
    id: json['id'] as int,
    name: json['name'] as String,
    profileUrl: json['profileUrl'] as String?,
    department: json['department'] as String?,
    knownFor: (json['knownFor'] as List? ?? []).cast<String>(),
  );
}

class FilmographyCredit {
  const FilmographyCredit({required this.item, required this.characters});

  final ContentItem item;
  final List<String> characters;

  factory FilmographyCredit.fromJson(Map<String, dynamic> json) =>
      FilmographyCredit(
        item: ContentItem.fromJson(
          (json['item'] as Map).cast<String, dynamic>(),
        ),
        characters: (json['characters'] as List).cast<String>(),
      );
}

class FilmographyGenre {
  const FilmographyGenre({required this.id, required this.name});

  final int id;
  final String name;

  factory FilmographyGenre.fromJson(Map<String, dynamic> json) =>
      FilmographyGenre(id: json['id'] as int, name: json['name'] as String);
}

class FilmographyPage {
  const FilmographyPage({
    required this.person,
    required this.genres,
    required this.credits,
    this.next,
  });

  final PersonSummary person;
  final List<FilmographyGenre> genres;
  final List<FilmographyCredit> credits;
  final String? next;

  factory FilmographyPage.fromJson(Map<String, dynamic> json) =>
      FilmographyPage(
        person: PersonSummary.fromJson(
          (json['person'] as Map).cast<String, dynamic>(),
        ),
        genres: (json['genres'] as List)
            .map(
              (value) => FilmographyGenre.fromJson(
                (value as Map).cast<String, dynamic>(),
              ),
            )
            .toList(),
        credits: (json['credits'] as List)
            .map(
              (value) => FilmographyCredit.fromJson(
                (value as Map).cast<String, dynamic>(),
              ),
            )
            .toList(),
        next: json['next'] as String?,
      );
}
