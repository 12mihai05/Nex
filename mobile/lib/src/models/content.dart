import '../core/runtime_label.dart';

import 'cast_credit.dart';

enum MediaType { movie, series }

class Availability {
  const Availability({
    required this.providerId,
    required this.providerName,
    required this.access,
    required this.owned,
    this.logoUrl,
  });
  final int providerId;
  final String providerName;
  final String access;
  final bool owned;
  final String? logoUrl;
  bool get isStreaming => switch (access) {
    'included' || 'free' || 'ads' => true,
    _ => false,
  };

  factory Availability.fromJson(Map<String, dynamic> json) => Availability(
    providerId: json['providerId'] as int? ?? 0,
    providerName: json['providerName'] as String? ?? 'Unknown provider',
    access: json['access'] as String? ?? 'subscription_required',
    owned: json['owned'] as bool? ?? false,
    logoUrl: json['logoUrl'] as String?,
  );
}

typedef ProviderEdition = ({
  String title,
  String provider,
  String region,
  Uri url,
});

ProviderEdition? _providerEdition(Object? json) {
  if (json case {
    'title': final String title,
    'provider': final String provider,
    'region': final String region,
    'url': final String url,
  }) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.isScheme('https') && uri.host.isNotEmpty) {
      return (title: title, provider: provider, region: region, url: uri);
    }
  }
  return null;
}

class ContentItem {
  const ContentItem({
    required this.id,
    required this.mediaType,
    required this.title,
    required this.overview,
    required this.genres,
    required this.moods,
    required this.availability,
    this.originalTitle,
    this.matchedTitle,
    this.providerEdition,
    this.year,
    this.runtimeMinutes,
    this.seasonCount,
    this.rating,
    this.posterUrl,
    this.backdropUrl,
    this.director,
    this.cast = const [],
    this.castCredits,
    this.castCount,
    this.metadataOnly = false,
    this.releaseDate,
    this.releaseCountry,
    this.cinemaDateKind,
    this.overviewLanguage,
    this.availabilityStatus,
    this.availabilityLink,
    this.recommendationExplanation,
  });
  final int id;
  final MediaType mediaType;
  final String title;
  final String? originalTitle;
  final String? matchedTitle;
  final ProviderEdition? providerEdition;
  final String overview;
  final int? year;
  final int? runtimeMinutes;
  final int? seasonCount;
  final double? rating;
  final String? posterUrl;
  final String? backdropUrl;
  final List<String> genres;
  final List<String> moods;
  final List<Availability> availability;
  final String? director;
  final List<String> cast;
  final List<CastCredit>? castCredits;
  final int? castCount;
  final bool metadataOnly;
  final String? releaseDate, releaseCountry;
  final String? cinemaDateKind, overviewLanguage;
  final String? availabilityStatus, availabilityLink;
  final String? recommendationExplanation;

  String get key => '${mediaType.name}:$id';
  String get metadata => [
    if (year != null) '$year',
    if (mediaType == MediaType.series)
      seasonCount == null
          ? 'Series'
          : '$seasonCount ${seasonCount == 1 ? 'season' : 'seasons'}'
    else if (runtimeLabel(runtimeMinutes) case final String runtime)
      runtime,
    if (rating != null) '${rating!.toStringAsFixed(1)}/10',
  ].join('  ·  ');
  Availability? get bestAvailability =>
      availability
          .where((entry) => entry.owned && entry.isStreaming)
          .firstOrNull ??
      availability.firstOrNull;

  factory ContentItem.fromRecommendation(Map<String, dynamic> result) {
    final explanation = (result['explanation'] as String?)?.trim();
    return ContentItem.fromJson(
      (result['item'] as Map).cast<String, dynamic>(),
      recommendationExplanation: explanation == null || explanation.isEmpty
          ? null
          : explanation,
    );
  }

  factory ContentItem.fromJson(
    Map<String, dynamic> json, {
    String? recommendationExplanation,
  }) => ContentItem(
    recommendationExplanation: recommendationExplanation,
    id: json['id'] as int,
    metadataOnly: json['metadataOnly'] as bool? ?? false,
    releaseDate: json['releaseDate'] as String?,
    releaseCountry: json['releaseCountry'] as String?,
    cinemaDateKind: json['cinemaDateKind'] as String?,
    overviewLanguage: json['overviewLanguage'] as String?,
    availabilityStatus: json['availabilityStatus'] as String?,
    availabilityLink: json['availabilityLink'] as String?,
    mediaType: json['mediaType'] == 'series'
        ? MediaType.series
        : MediaType.movie,
    title: json['title'] as String,
    originalTitle: json['originalTitle'] as String?,
    matchedTitle: json['matchedTitle'] as String?,
    providerEdition: _providerEdition(json['providerEdition']),
    overview: json['overview'] as String? ?? '',
    year: json['year'] as int?,
    runtimeMinutes: json['runtimeMinutes'] as int?,
    seasonCount: json['seasonCount'] as int?,
    rating: (json['rating'] as num?)?.toDouble(),
    posterUrl: json['posterUrl'] as String?,
    backdropUrl: json['backdropUrl'] as String?,
    director: json['director'] as String?,
    genres: (json['genres'] as List? ?? []).cast<String>(),
    moods: (json['moods'] as List? ?? []).cast<String>(),
    cast: (json['cast'] as List? ?? []).cast<String>(),
    castCount: json['castCount'] as int?,
    castCredits: (json['castCredits'] as List?)
        ?.map(
          (value) =>
              CastCredit.fromJson((value as Map).cast<String, dynamic>()),
        )
        .toList(),
    availability: (json['availability'] as List? ?? [])
        .map(
          (value) =>
              Availability.fromJson((value as Map).cast<String, dynamic>()),
        )
        .toList(),
  );
}

/// A specific recommendation was selected. Ordinary title links still carry
/// only a ContentItem, even when its artwork came from a recommendation.
class TitleRecommendation {
  const TitleRecommendation(this.item);
  final ContentItem item;
}

class ContentRow {
  const ContentRow(this.title, this.subtitle, this.items, {this.id});
  final String? id;
  final String title;
  final String? subtitle;
  final List<ContentItem> items;
}
