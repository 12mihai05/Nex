import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/tv_guide_time.dart';
import '../data/api_client.dart';

import '../models/content.dart';
import '../models/tv_program.dart';
import '../state/app_controller.dart';
import 'skeleton.dart';

class TitleBroadcasts extends ConsumerStatefulWidget {
  const TitleBroadcasts({super.key, required this.item});
  final ContentItem item;
  @override
  ConsumerState<TitleBroadcasts> createState() => _TitleBroadcastsState();
}

class _TitleBroadcastsState extends ConsumerState<TitleBroadcasts> {
  late Future<TitleAirings> request;
  final elapsed = Stopwatch()..start();
  Timer? boundary;
  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    boundary?.cancel();
    elapsed.reset();
    request = ref.read(appControllerProvider).demoMode
        ? Future.value((
            programs: <TvProgram>[],
            serverNow: DateTime.now().toUtc(),
          ))
        : ref
              .read(nexApiClientProvider)
              .titleAirings(widget.item.mediaType.name, widget.item.id);
  }

  @override
  void dispose() {
    boundary?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TitleBroadcasts oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.key != widget.item.key) load();
  }

  @override
  Widget build(BuildContext context) {
    final zone = TvGuideTime.forCountry(
      ref.watch(appControllerProvider.select((s) => s.country)),
    );
    ref.listen(
      appControllerProvider.select(
        (s) => (s.country, s.demoMode, s.authenticated),
      ),
      (old, next) {
        if (old != next) setState(load);
      },
    );
    return FutureBuilder<TitleAirings>(
      future: request,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const NexSkeleton(
            child: ChannelListSkeleton(schedule: true, height: 180),
          );
        }
        if (snapshot.hasError) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('TV listings could not be checked.'),
              TextButton(
                onPressed: () => setState(load),
                child: const Text('Retry'),
              ),
            ],
          );
        }
        final airings = snapshot.requireData;
        final now = airings.serverNow.add(elapsed.elapsed);
        final programmes = airings.programs
            .where((p) => p.endsAt.isAfter(now))
            .toList();
        if (programmes.isEmpty) {
          return const ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.tv_outlined),
            title: Text('No verified broadcasts in the available guide'),
            subtitle: Text(
              'Listings may be incomplete. This does not mean it isn’t airing.',
            ),
          );
        }
        // Refresh relative dates and LIVE state exactly when a label can change.
        final next = [
          zone.midnight(zone.at(now), daysLater: 1),
          for (final p in programmes) ...[
            if (p.startsAt.isAfter(now)) p.startsAt,
            p.endsAt,
          ],
        ].reduce((a, b) => a.isBefore(b) ? a : b);
        boundary?.cancel();
        boundary = Timer(next.difference(now), () {
          if (mounted) setState(() {});
        });
        return Column(
          children: [
            for (final p in programmes)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  p.isLiveAt(now) ? Icons.live_tv : Icons.tv_outlined,
                ),
                title: Text(broadcastLabel(p, now: now, guideTime: zone)),
                subtitle: Text(
                  '${p.isLiveAt(now) ? 'LIVE · ' : ''}${zone.dateTime(p.startsAt)} – ${zone.time(p.endsAt, withZone: true)}\n${p.title}',
                ),
                isThreeLine: true,
              ),
          ],
        );
      },
    );
  }
}

String broadcastLabel(
  TvProgram program, {
  DateTime? now,
  TvGuideTime? guideTime,
}) {
  final instant = now ?? DateTime.now();
  final today = guideTime?.at(instant) ?? instant.toLocal();
  final start = guideTime?.at(program.startsAt) ?? program.startsAt.toLocal();
  if (program.isLiveAt(instant)) {
    return 'Live now on ${program.channel}';
  }
  final days = DateTime.utc(
    start.year,
    start.month,
    start.day,
  ).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
  final when = days <= 0
      ? 'Today'
      : days == 1
      ? 'Tomorrow'
      : 'In $days days';
  return '$when on ${program.channel}';
}
