import '../core/runtime_label.dart';

class TvProgram {
  const TvProgram({
    required this.id,
    required this.title,
    required this.channel,
    required this.startsAt,
    required this.endsAt,
    this.description,
    this.logoUrl,
    this.country,
    this.channelId = '',
    this.favorite = false,
  });
  final String id;
  final String title;
  final String channel;
  final DateTime startsAt;
  final DateTime endsAt;
  final String? description;
  final String? logoUrl;
  final String? country;
  final String channelId;
  final bool favorite;
  String? get durationLabel =>
      runtimeLabel(endsAt.difference(startsAt).inMinutes);

  factory TvProgram.fromJson(Map<String, dynamic> json) => TvProgram(
    id: json['id'] as String,
    title: json['title'] as String,
    channel: (json['channel'] as Map)['name'] as String,
    channelId: (json['channel'] as Map)['id'] as String? ?? '',
    startsAt: DateTime.parse(json['startAt'] as String).toUtc(),
    endsAt: DateTime.parse(json['endAt'] as String).toUtc(),
    description: json['description'] as String?,
    logoUrl: (json['channel'] as Map)['logoUrl'] as String?,
    country: json['country'] as String?,
    favorite: json['favorite'] == true,
  );
  bool get isLive => isLiveAt(DateTime.now());
  bool isLiveAt(DateTime now) => !startsAt.isAfter(now) && endsAt.isAfter(now);
}
