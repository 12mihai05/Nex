import 'package:flutter/material.dart';

import '../widgets/release_details.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/content.dart';
import '../state/app_controller.dart';
import '../widgets/artwork.dart';
import '../widgets/title_feedback.dart';
import '../widgets/title_broadcasts.dart';
import '../widgets/title_extras.dart';

class DetailScreen extends ConsumerWidget {
  const DetailScreen({
    super.key,
    required this.item,
    this.watchOffersPending = false,
    this.watchOffersFailed = false,
    this.onRetryWatchOffers,
  });
  final ContentItem item;
  final bool watchOffersPending, watchOffersFailed;
  final VoidCallback? onRetryWatchOffers;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appControllerProvider);
    final controller = ref.read(appControllerProvider.notifier);
    final saved = state.watchlist.contains(item.key);
    final availabilityFailed =
        watchOffersFailed || item.availabilityStatus == 'unavailable';
    final watchLink = Uri.tryParse(item.availabilityLink ?? '');
    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 320,
            pinned: true,
            stretch: true,
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  Artwork(
                    url: item.backdropUrl,
                    fallbackUrl: item.posterUrl,
                    borderRadius: 0,
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.black12,
                          Colors.transparent,
                          Colors.black87,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 36),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    style: Theme.of(context).textTheme.displaySmall,
                  ),
                  const SizedBox(height: 7),
                  Text(
                    item.metadata,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: item.genres
                        .map((genre) => Chip(label: Text(genre)))
                        .toList(),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => controller.toggleWatchlist(item),
                          icon: Icon(
                            saved ? Icons.bookmark : Icons.bookmark_outline,
                          ),
                          label: Text(saved ? 'In Watchlist' : 'Want to see'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  TitleFeedback(item: item),
                  const SizedBox(height: 24),
                  TitleExtras(item: item),
                  ReleaseDetails(item: item),
                  const SizedBox(height: 28),
                  Text(
                    'The premise',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 9),
                  SelectableText(
                    item.overview.trim().isEmpty
                        ? 'A synopsis is not available right now.'
                        : item.overview,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  if (item.overviewLanguage == 'ro')
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Synopsis available in Romanian',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ...[
                    const SizedBox(height: 20),
                    Text(
                      'Cast & crew',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    SelectableText(
                      [
                        if (item.director?.trim().isNotEmpty ?? false)
                          'Directed by ${item.director}',
                        if (item.cast.any((name) => name.trim().isNotEmpty))
                          item.cast
                              .where((name) => name.trim().isNotEmpty)
                              .join(', '),
                        if (!(item.director?.trim().isNotEmpty ?? false) &&
                            !item.cast.any((name) => name.trim().isNotEmpty))
                          'Cast and crew information is not available right now.',
                      ].join('\n'),
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                  ],
                  const SizedBox(height: 28),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer
                          .withValues(alpha: .45),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'WHY THIS',
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                        const SizedBox(height: 8),
                        SelectableText(
                          controller.reasonFor(item),
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),
                  Text(
                    'Watch now',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 10),
                  if (watchOffersPending)
                    const ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('Checking watch availability…'),
                    )
                  else if (availabilityFailed)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.info_outline),
                      title: Text(
                        'Could not check watch availability in ${state.country}.',
                      ),
                      trailing: onRetryWatchOffers == null
                          ? null
                          : TextButton(
                              onPressed: onRetryWatchOffers,
                              child: const Text('Retry'),
                            ),
                    )
                  else ...[
                    if (item.availability.isEmpty)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.info_outline),
                        title: Text(
                          'No watch offers reported in ${state.country}.',
                        ),
                      )
                    else
                      ...item.availability.map(
                        (availability) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            child: Text(
                              availability.providerName.characters.first,
                            ),
                          ),
                          title: Text(availability.providerName),
                          subtitle: Text(switch (availability.access) {
                            'included' ||
                            'subscription_required' => 'Subscription',
                            'free' => 'Free',
                            'ads' => 'Free with ads',
                            'rent' => 'Rent',
                            'buy' => 'Buy',
                            _ => 'Access type unknown',
                          }),
                          trailing:
                              (state.demoMode
                                  ? state.providers.contains(
                                      availability.providerId,
                                    )
                                  : availability.owned)
                              ? const Tooltip(
                                  message: 'Your service',
                                  child: Icon(Icons.check_circle_outline),
                                )
                              : null,
                        ),
                      ),
                    if (item.availabilityStatus == 'reported')
                      const Text('Availability data by JustWatch'),
                    if (watchLink != null &&
                        watchLink.scheme == 'https' &&
                        watchLink.hasAuthority)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: () async {
                            bool opened;
                            try {
                              opened = await launchUrl(
                                watchLink,
                                mode: LaunchMode.externalApplication,
                              );
                            } catch (_) {
                              opened = false;
                            }
                            if (!opened && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Could not open watch options.',
                                  ),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.open_in_new),
                          label: const Text('Open regional watch options'),
                        ),
                      ),
                  ],
                  const SizedBox(height: 22),
                  Text('On TV', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  TitleBroadcasts(item: item),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
