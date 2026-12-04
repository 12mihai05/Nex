class CastCredit {
  const CastCredit({
    required this.id,
    required this.name,
    required this.order,
    this.character,
    this.profileUrl,
  });

  final int id, order;
  final String name;
  final String? character, profileUrl;

  factory CastCredit.fromJson(Map<String, dynamic> json) => CastCredit(
    id: json['id'] as int,
    name: json['name'] as String,
    order: json['order'] as int,
    character: json['character'] as String?,
    profileUrl: json['profileUrl'] as String?,
  );
}
