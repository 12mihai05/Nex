import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_controller.dart';

import '../models/content.dart';
import '../core/theme.dart';
import 'artwork.dart';

import '../core/date_labels.dart';

class ContentCard extends ConsumerWidget {
  const ContentCard({
    super.key,
    required this.item,
    this.width = 144,
    this.fromRecommendation = false,
    this.onLongPress,
  });
  final ContentItem item;
  final double width;
  final bool fromRecommendation;
  final VoidCallback? onLongPress;

  static const gridAspectRatio = .46;
  static double shelfHeight(BuildContext context) =>
      218 + MediaQuery.textScalerOf(context).scale(92);

  static bool wrapsCaption(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(12) > 16;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(
      appControllerProvider.select((s) => s.watchlist.contains(item.key)),
    );
    final available = item.bestAvailability;
    final caption = available == null ? null : _offerCaption(available);
    final wraps = wrapsCaption(context);
    final metadataStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(fontSize: 11);
    final metadataParts = item.metadata
        .split('  ·  ')
        .where((part) => part.isNotEmpty)
        .map(
          (part) => part
              .replaceAllMapped(
                RegExp(r'(\d+) seasons?'),
                (m) => '${m[1]} seas.',
              )
              .replaceAllMapped(RegExp(r'(\d+\.\d+)/10'), (m) => '★ ${m[1]}'),
        )
        .toList();
    final availabilityLabel = caption == null
        ? 'Availability unknown'
        : available!.owned
        ? '$caption. Your service'
        : caption;
    final seen = ref.watch(
      appControllerProvider.select((s) => s.watched.contains(item.key)),
    );
    return Semantics(
      button: true,
      label: [
        item.title,
        ?item.matchedTitle,
        item.metadata,
        availabilityLabel,
      ].where((label) => label.isNotEmpty).join('. '),
      child: SizedBox(
        width: width,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => context.push(
            '/title/${item.mediaType.name}/${item.id}',
            extra: fromRecommendation ? TitleRecommendation(item) : item,
          ),
          onLongPress: onLongPress,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: AspectRatio(
                  aspectRatio: 2 / 3,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Artwork(url: item.posterUrl),
                      if (seen)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: .8),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: const Text(
                              'Seen',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ),
                      if (saved)
                        const Positioned(
                          top: 8,
                          right: 8,
                          child: Tooltip(
                            message: 'Want to see',
                            child: CircleAvatar(
                              radius: 15,
                              backgroundColor: NexColors.ember,
                              child: Icon(
                                Icons.bookmark,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              if (item.matchedTitle case final alias?)
                Text(
                  'Also called $alias',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              if (metadataParts.isNotEmpty) ...[
                const SizedBox(height: 3),
                if (wraps)
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final part in metadataParts)
                        Text(part, style: metadataStyle),
                    ],
                  )
                else
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      metadataParts.join(' · '),
                      style: metadataStyle,
                    ),
                  ),
              ],
              if (caption != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Tooltip(
                    message: availabilityLabel,
                    excludeFromSemantics: true,
                    child: Text(
                      caption,
                      maxLines: wraps ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              if (calendarDateLabel(item.releaseDate, shortMonth: true)
                  case final String date when item.releaseCountry != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${item.cinemaDateKind == 'reissue' ? 'Cinema run' : 'Cinema'} · $date',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _offerCaption(Availability offer) {
  final access = switch (offer.access) {
    'included' => offer.owned ? 'Included' : 'Subscription',
    'subscription_required' => 'Subscription',
    'free' => 'Free',
    'ads' => 'Free with ads',
    'rent' => 'Rent',
    'buy' => 'Buy',
    _ => null,
  };
  return access == null
      ? offer.providerName
      : '$access · ${offer.providerName}';
}
