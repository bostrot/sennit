import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/show_more.dart';

/// Above this many chats a list page gets a search field: a short list is
/// read at a glance, a long one is looked up.
const kChatListSearchThreshold = 8;

/// The row in a settings screen that stands for a list of chats: its name,
/// how many there are, and a way into the page that lists them.
///
/// Lists of chats grow without bound — people mute dozens — and inline they
/// push every setting below them out of reach, so a screen shows this row
/// and the list lives on its own page.
class ChatListRow extends StatelessWidget {
  const ChatListRow({
    super.key,
    required this.title,
    required this.count,
    required this.icon,
    required this.page,
  });

  final String title;
  final int count;
  final IconData icon;
  final WidgetBuilder page;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(context.l10n.settingsChatsCount(count)),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () =>
        Navigator.of(context).push(MaterialPageRoute<void>(builder: page)),
  );
}

/// A page that lists chats under an explanation, with a search field once
/// the list is long enough to need one.
///
/// [ids] arrive sorted; [titles] resolves the ones the inbox knows, and an
/// unresolved chat is matched and shown by its id.
class ChatListPage extends StatefulWidget {
  const ChatListPage({
    super.key,
    required this.title,
    required this.explanation,
    this.more,
    required this.empty,
    required this.ids,
    required this.titles,
    required this.row,
    this.footer,
  });

  final String title;
  final String explanation;

  /// What [explanation] leaves out, folded under "Show more".
  final String? more;
  final String empty;
  final List<String> ids;
  final Map<String, String> titles;
  final Widget Function(BuildContext context, String id) row;
  final Widget? footer;

  @override
  State<ChatListPage> createState() => _ChatListPageState();
}

class _ChatListPageState extends State<ChatListPage> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final searchable = widget.ids.length > kChatListSearchThreshold;
    final query = searchable ? _query.text.trim().toLowerCase() : '';
    final shown = query.isEmpty
        ? widget.ids
        : [
            for (final id in widget.ids)
              if ((widget.titles[id] ?? id).toLowerCase().contains(query)) id,
          ];
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    return Scaffold(
      appBar: WeftAppBar(title: Text(widget.title)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            ShortText(
              widget.explanation,
              more: widget.more,
              about: widget.title,
              style: muted,
            ),
            widget.more == null
                ? const SizedBox(height: WeftSpace.md)
                : const ShowMoreGap(WeftSpace.md),
            if (searchable) ...[
              TextField(
                controller: _query,
                inputFormatters: const [TabMovesFocusFormatter()],
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: context.l10n.settingsChatsSearchHint,
                ),
              ),
              const SizedBox(height: WeftSpace.sm),
            ],
            if (widget.ids.isEmpty)
              Text(widget.empty, style: muted)
            else if (shown.isEmpty)
              Text(context.l10n.settingsChatsNoMatch, style: muted),
            for (final id in shown) widget.row(context, id),
            if (widget.footer case final footer?) ...[
              const SizedBox(height: WeftSpace.sm),
              footer,
            ],
          ],
        ),
      ),
    );
  }
}
