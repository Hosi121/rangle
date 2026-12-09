import 'package:flutter/material.dart';

import 'community_api.dart';

class ParentDiscoveryButton extends StatefulWidget {
  const ParentDiscoveryButton({
    super.key,
    required this.api,
    required this.clip,
    required this.parent,
    required this.openReplay,
  });
  final CommunityApi api;
  final String clip, parent;
  final ValueChanged<Uri> openReplay;

  @override
  State<ParentDiscoveryButton> createState() => _ParentDiscoveryButtonState();
}

class _ParentDiscoveryButtonState extends State<ParentDiscoveryButton> {
  bool _loading = false;

  Future<void> _open() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final parent = await widget.api.discovery(widget.clip, widget.parent);
      final link = parent.discoveryLink(widget.clip);
      if (link == null || parent.id != widget.parent) {
        throw const CommunityFailure('discovery_parent_missing');
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        widget.openReplay(link);
      }
    } catch (e) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        final message =
            e is CommunityFailure && e.code == 'discovery_parent_missing'
            ? '元の発見は現在表示できません。'
            : communityMessage(e);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: _loading ? null : _open,
    icon: const Icon(Icons.reply),
    label: Text(_loading ? '読み込み中…' : '元の発見を見る'),
  );
}
