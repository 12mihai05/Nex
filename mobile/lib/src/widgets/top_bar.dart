import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'nex_mark.dart';

class NexTopBar extends StatelessWidget implements PreferredSizeWidget {
  const NexTopBar({
    super.key,
    this.title = 'Nex',
    this.extraActions = const [],
    this.showSearch = true,
    this.showNotifications = false,
    this.showProfile = true,
    this.showMark = true,
    this.automaticallyImplyLeading = true,
    this.leading,
  });
  final String title;
  final List<Widget> extraActions;
  final bool showSearch;
  final bool showNotifications;
  final bool showProfile, showMark, automaticallyImplyLeading;
  final Widget? leading;
  @override
  Size get preferredSize => const Size.fromHeight(64);
  @override
  Widget build(BuildContext context) => AppBar(
    toolbarHeight: leading == null ? null : 64,
    leading: leading,
    automaticallyImplyLeading: automaticallyImplyLeading,
    titleSpacing: leading == null ? 20 : 6,
    backgroundColor: Colors.transparent,
    scrolledUnderElevation: 0,
    title: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showMark) ...[const NexMark(size: 32), const SizedBox(width: 8)],
        Flexible(
          child: Text(
            title,
            maxLines: leading == null ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: leading == null ? 25 : 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -1,
            ),
          ),
        ),
      ],
    ),
    actions: [
      ...extraActions,
      if (showSearch || showNotifications)
        IconButton(
          tooltip: 'Notifications',
          onPressed: () => context.push('/notifications'),
          icon: const Icon(Icons.notifications_outlined),
        ),
      if (showSearch)
        IconButton(
          tooltip: 'Search',
          onPressed: () => context.push('/search'),
          icon: const Icon(Icons.search_rounded),
        ),
      if (showProfile)
        IconButton(
          tooltip: 'Profile',
          onPressed: () => context.push('/profile'),
          icon: const CircleAvatar(
            radius: 17,
            child: Icon(Icons.person_outline, size: 20),
          ),
        ),
      const SizedBox(width: 10),
    ],
  );
}
