import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../models/cast_credit.dart';
import '../models/content.dart';
import '../models/people.dart';
import '../state/app_controller.dart';
import 'person_portrait.dart';

class TitleCast extends ConsumerStatefulWidget {
  const TitleCast({super.key, required this.item});

  final ContentItem item;

  @override
  ConsumerState<TitleCast> createState() => _TitleCastState();
}

class _TitleCastState extends ConsumerState<TitleCast> {
  Future<List<CastCredit>?>? castRequest;

  @override
  void initState() {
    super.initState();
    loadLegacyCast();
  }

  @override
  void didUpdateWidget(covariant TitleCast oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.key != oldWidget.item.key ||
        widget.item.castCredits != oldWidget.item.castCredits ||
        widget.item.cast.isEmpty != oldWidget.item.cast.isEmpty) {
      loadLegacyCast();
    }
  }

  void loadLegacyCast() {
    final item = widget.item;
    castRequest =
        item.castCredits == null &&
            item.cast.isNotEmpty &&
            !ref.read(appControllerProvider).demoMode
        ? fetchFullCast()
        : null;
  }

  Future<List<CastCredit>?> fetchFullCast() async {
    try {
      final item = widget.item;
      return await ref
          .read(nexApiClientProvider)
          .titleCast(item.mediaType.name, item.id);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final director = item.director?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Cast & crew', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        if (director.isNotEmpty) SelectableText('Directed by $director'),
        FutureBuilder<List<CastCredit>?>(
          future: castRequest,
          builder: (context, snapshot) {
            final finished = snapshot.connectionState == ConnectionState.done;
            final response = finished ? snapshot.data : null;
            final hadPreview = item.castCredits?.isNotEmpty ?? false;
            final fullCast = response?.isEmpty == true && hadPreview
                ? null
                : response;
            final failed = finished && fullCast == null;
            final pending = castRequest != null && !finished;
            final credits = fullCast ?? item.castCredits ?? const [];
            if (credits.isNotEmpty) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _CastRow(key: ValueKey(item.key), credits: credits),
                  if (fullCast == null &&
                      (item.castCount ?? 0) > credits.length)
                    TextButton(
                      onPressed: pending
                          ? null
                          : () => setState(() => castRequest = fetchFullCast()),
                      child: Text(
                        pending
                            ? 'Loading cast…'
                            : failed
                            ? 'Retry full cast'
                            : 'Show full cast',
                      ),
                    ),
                ],
              );
            }
            final names = item.cast
                .map((name) => name.trim())
                .where((name) => name.isNotEmpty);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (names.isNotEmpty)
                  SelectableText(names.join(', '))
                else if (director.isEmpty)
                  const Text(
                    'Cast and crew information is not available right now.',
                  ),
                if (failed)
                  TextButton(
                    onPressed: () =>
                        setState(() => castRequest = fetchFullCast()),
                    child: const Text('Retry cast portraits'),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _CastRow extends StatelessWidget {
  const _CastRow({super.key, required this.credits});
  final List<CastCredit> credits;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    return SizedBox(
      height: 110 + scale.scale(19) * 2 + scale.scale(17) * 2,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: credits.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final cast = credits[index];
          final character = cast.character;
          void open() => context.push(
            '/person/${cast.id}',
            extra: PersonSummary(
              id: cast.id,
              name: cast.name,
              profileUrl: cast.profileUrl,
            ),
          );
          return Semantics(
            button: true,
            label: character == null ? cast.name : '${cast.name} as $character',
            onTap: open,
            excludeSemantics: true,
            child: InkWell(
              onTap: open,
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 108,
                child: Column(
                  children: [
                    SizedBox(
                      width: 80,
                      height: 91,
                      child: PersonPortrait(url: cast.profileUrl),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      cast.name,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    if (character != null)
                      Text(
                        character,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
