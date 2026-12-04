import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/demo_data.dart';
import '../models/content.dart';
import '../state/app_controller.dart';
import '../widgets/skeleton.dart';
import 'detail_screen.dart';

class TitleLoader extends ConsumerStatefulWidget {
  const TitleLoader({
    super.key,
    required this.id,
    required this.mediaType,
    this.preview,
    this.recommendationExplanation,
  });
  final int id;
  final String mediaType;
  final ContentItem? preview;
  final String? recommendationExplanation;
  @override
  ConsumerState<TitleLoader> createState() => _TitleLoaderState();
}

class _TitleLoaderState extends ConsumerState<TitleLoader> {
  late Future<ContentItem?> item;
  ContentItem? preview;
  String? recommendationExplanation;
  @override
  void initState() {
    super.initState();
    preview = widget.preview;
    recommendationExplanation = widget.recommendationExplanation;
    load();
  }

  @override
  void didUpdateWidget(covariant TitleLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recommendationExplanation !=
        widget.recommendationExplanation) {
      recommendationExplanation = widget.recommendationExplanation;
    }
  }

  void load() {
    item = ref.read(appControllerProvider).demoMode
        ? Future.value(
            preview ??
                demoCatalog
                    .where(
                      (i) =>
                          i.id == widget.id &&
                          i.mediaType.name == widget.mediaType,
                    )
                    .firstOrNull,
          )
        : loadLiveTitle();
  }

  Future<ContentItem?> loadLiveTitle() async {
    try {
      return await ref
          .read(nexApiClientProvider)
          .title(widget.mediaType, widget.id);
    } catch (_) {
      // Country changes can start a request before the FutureBuilder rebuilds.
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      appControllerProvider.select(
        (state) => (state.authenticated, state.demoMode, state.country),
      ),
      (previous, next) => setState(() {
        if (previous?.$1 != next.$1 || previous?.$2 != next.$2) {
          preview = null;
          recommendationExplanation = null;
        }
        load();
      }),
    );
    return FutureBuilder<ContentItem?>(
      future: item,
      builder: (context, snapshot) {
        final pending = snapshot.connectionState != ConnectionState.done;
        final loaded = pending || snapshot.hasError ? null : snapshot.data;
        if (loaded != null) preview = loaded;
        final display = loaded ?? preview;
        if (display != null) {
          return DetailScreen(
            item: display,
            recommendationExplanation: recommendationExplanation,
            watchOffersPending: pending,
            watchOffersFailed: !pending && loaded == null,
            onRetryWatchOffers: () => setState(load),
          );
        }
        if (pending) {
          return Scaffold(
            body: CustomScrollView(
              slivers: [
                const SliverAppBar(
                  expandedHeight: 320,
                  pinned: true,
                  flexibleSpace: FlexibleSpaceBar(
                    background: NexSkeleton(
                      child: SkeletonBlock(height: 320, radius: 0),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 22, 20, 36),
                    child: NexSkeleton(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SkeletonBlock(
                            height: 32,
                            width: 230,
                            radius: 4,
                          ),
                          const SizedBox(height: 7),
                          const SkeletonBlock(
                            height: 18,
                            width: 170,
                            radius: 4,
                          ),
                          const SizedBox(height: 12),
                          const Wrap(
                            spacing: 7,
                            children: [
                              SkeletonBlock(height: 38, width: 80, radius: 14),
                              SkeletonBlock(height: 38, width: 100, radius: 14),
                            ],
                          ),
                          const SizedBox(height: 24),
                          for (
                            var i = 0;
                            i < (MediaQuery.sizeOf(context).height / 80).ceil();
                            i++
                          )
                            const Padding(
                              padding: EdgeInsets.only(bottom: 10),
                              child: SkeletonBlock(height: 16, radius: 4),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        return Scaffold(
          appBar: AppBar(),
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('This title could not be loaded.'),
                TextButton(
                  onPressed: () => setState(load),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
