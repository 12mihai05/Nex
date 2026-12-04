import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

class PersonPortrait extends StatelessWidget {
  const PersonPortrait({super.key, this.url, this.radius = 12});

  final String? url;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(Icons.person_outline, color: colors.onSurfaceVariant),
      ),
    );
    final source = url;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: source == null || source.isEmpty
          ? placeholder
          : CachedNetworkImage(
              imageUrl: source,
              fit: BoxFit.cover,
              placeholder: (_, _) => placeholder,
              errorWidget: (_, _, _) => placeholder,
            ),
    );
  }
}
