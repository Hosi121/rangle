import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/clip.dart';
import '../community/account_controller.dart';
import '../community/account_dialog.dart';
import '../community/community_api.dart';
import '../widgets/feed_sheet.dart';
import 'share_clip.dart';

Future<void> showClipShare(
  BuildContext context, {
  required Clip clip,
  AccountController? account,
  required ClipShareAction share,
  required double width,
  Duration? position,
  SharedReplayView? view,
  Future<ReplayShareImage?> Function()? captureImage,
  bool angleUnavailable = false,
  Uri? arrivalLink,
  String? eventChannel,
  MomentShareResult? onMomentShareResult,
}) => showFeedSheet(
  context,
  title: view == null ? 'ハイライトを共有' : 'この角度を共有',
  width: width,
  builder: (_) => _ShareSheet(
    clip: clip,
    parent: discoveryReplyTarget(arrivalLink ?? Uri.base, clip.id),
    account: account,
    share: share,
    position: position,
    view: view,
    captureImage: captureImage,
    angleUnavailable: angleUnavailable,
    eventChannel: eventChannel,
    onMomentShareResult: onMomentShareResult,
  ),
);

class _ShareSheet extends StatefulWidget {
  const _ShareSheet({
    required this.clip,
    this.parent,
    this.account,
    required this.share,
    this.position,
    this.view,
    this.captureImage,
    required this.angleUnavailable,
    this.eventChannel,
    this.onMomentShareResult,
  });

  final Clip clip;
  final String? parent;
  final AccountController? account;
  final ClipShareAction share;
  final Duration? position;
  final SharedReplayView? view;
  final Future<ReplayShareImage?> Function()? captureImage;
  final bool angleUnavailable;
  final String? eventChannel;
  final MomentShareResult? onMomentShareResult;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

enum _ShareTarget { angle, moment, start }

class _ShareSheetState extends State<_ShareSheet> {
  bool _busy = false;
  bool _reply = true;
  (String, String, String?, String?, String?)? _lastSubmission;
  String? _requestId;
  String? _publishedId;

  Future<void> _publish() async {
    final account = widget.account;
    if (_busy || account == null || _position == null) return;
    final note = _discoveryController.text.trim();
    final time = _position!.inMilliseconds.toString();
    final view = _view?.toParameter();
    setState(() {
      _busy = true;
      _message = null;
      _manualCopy = null;
    });
    try {
      if (account.user == null && !await showAccountDialog(context, account)) {
        return;
      }
      if (!mounted || account.user == null) return;
      final parent = _reply ? widget.parent : null;
      final submission = (account.user!.id, note, time, view, parent);
      if (submission != _lastSubmission) {
        _requestId = CommunityApi.requestId();
        _lastSubmission = submission;
      }
      final post = await account.api.comment(
        widget.clip.id,
        note,
        _requestId!,
        replyTo: parent,
        replayTime: time,
        replayView: view,
      );
      if (mounted) {
        setState(() {
          _publishedId = post.id;
          _message = parent == null ? 'この場面のコメントに発見を投稿しました' : '元の発見に返信しました';
        });
      }
    } catch (error) {
      if (error is CommunityFailure && error.code == 'not_authenticated') {
        account.expired();
      }
      if (mounted) setState(() => _message = communityMessage(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  final _discoveryController = TextEditingController();
  String? _message;
  String? _manualCopy;
  ReplayShareImage? _image;
  Uint8List? _previewBytes;
  Future<ReplayShareImage?>? _pendingImage;
  late _ShareTarget _target = widget.position == null
      ? _ShareTarget.start
      : widget.view == null
      ? _ShareTarget.moment
      : _ShareTarget.angle;

  Duration? get _position =>
      _target == _ShareTarget.start ? null : widget.position;
  SharedReplayView? get _view =>
      _target == _ShareTarget.angle ? widget.view : null;
  Uri get _link {
    final link = clipLink(
      Uri.base,
      widget.clip.id,
      position: _position,
      fromShare: true,
      view: _view,
      eventChannel: widget.eventChannel,
      discovery: _discoveryController.text,
    );
    final post = _publishedId;
    return post == null
        ? link
        : link.replace(
            queryParameters: {...link.queryParameters, 'post': post},
          );
  }

  @override
  void dispose() {
    _discoveryController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (_target == _ShareTarget.angle && widget.captureImage != null) {
      unawaited(_prepareImage());
    }
  }

  Future<ReplayShareImage?> _prepareImage() {
    if (_image != null) return Future.value(_image);
    return _pendingImage ??=
        Future<ReplayShareImage?>.sync(widget.captureImage!)
            .then((image) {
              if (mounted && image != null) {
                _image = image;
                unawaited(_loadPreview(image));
              }
              return image;
            }, onError: (Object _, StackTrace _) => null)
            .whenComplete(() {
              if (mounted) setState(() => _pendingImage = null);
            });
  }

  Future<void> _loadPreview(ReplayShareImage image) async {
    try {
      final bytes = await image.previewBytes();
      if (mounted && bytes != null) setState(() => _previewBytes = bytes);
    } catch (_) {
      // Sharing the link remains available if the preview cannot be decoded.
    }
  }

  void _select(_ShareTarget? target) {
    if (_busy || target == null || target == _target) return;
    setState(() {
      _target = target;
      _publishedId = null;
      _message = null;
      _manualCopy = null;
    });
  }

  Future<void> _run({
    required bool copy,
    ReplayShareImage? image,
    bool includeMessage = false,
  }) async {
    if (_busy) return;
    final position = _position;
    final view = _view;
    final link = _link;
    final note = _discoveryController.text.trim();
    final invitation = includeMessage
        ? (note.isEmpty ? replayShareMessage(link) : note)
        : null;
    final copiedText = invitation == null ? '$link' : '$invitation\n$link';
    final report = widget.onMomentShareResult;
    setState(() {
      _busy = true;
      _message = null;
      _manualCopy = null;
    });
    try {
      final ShareResult result;
      if (image != null) {
        result = await image.share(widget.clip.title, link);
      } else if (copy) {
        await Clipboard.setData(ClipboardData(text: copiedText));
        result = ShareResult.copied;
      } else if (_publishedId != null) {
        result = await shareReplayLink(widget.clip.title, link);
      } else {
        result = await widget.share(
          widget.clip,
          position: position,
          view: view,
          eventChannel: link.queryParameters['channel'],
          discovery: parseSharedDiscovery(link),
        );
      }
      if (link.queryParameters['via'] == 'share') {
        report?.call(
          result,
          includesAngle: link.queryParameters.containsKey('view'),
        );
      }
      if (!mounted) return;
      setState(() {
        _message = switch (result) {
          ShareResult.copied =>
            invitation == null ? 'リンクをコピーしました' : 'メッセージとリンクをコピーしました',
          ShareResult.shared =>
            image == null ? '端末の共有にリンクを渡しました' : '端末の共有に画像とリンクを渡しました',
          ShareResult.cancelled => null,
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _manualCopy = image == null ? copiedText : null;
        _message = image == null
            ? invitation == null
                  ? 'リンクを選択してコピーしてください。'
                  : 'メッセージとリンクを選択してコピーしてください。'
            : '画像を共有できませんでした。リンクのコピーか画像の保存をお試しください。';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveImage() async {
    if (_busy || widget.captureImage == null || _target != _ShareTarget.angle) {
      return;
    }
    setState(() {
      _busy = true;
      _manualCopy = null;
      _message = null;
    });
    var requested = false;
    try {
      final image = await _prepareImage();
      if (!mounted) return;
      if (image != null) {
        image.download();
        requested = true;
      }
    } catch (_) {
      // A hidden or replaced replay can no longer be captured.
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = requested ? '画像のダウンロードを開始しました' : '画像を保存できませんでした。';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final link = _link;
    final invalidNote =
        _position != null &&
        _discoveryController.text.trim().isNotEmpty &&
        parseSharedDiscovery(link) == null;
    final deviceFirst = supportsDeviceShare(widget.clip, link);
    const copy = (icon: Icons.link, label: 'リンクをコピー');
    const device = (icon: Icons.ios_share, label: '端末の共有を開く');
    final (primary, secondary) = deviceFirst ? (device, copy) : (copy, device);
    final image = _target == _ShareTarget.angle ? _image : null;
    final preview = _target == _ShareTarget.angle ? _previewBytes : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(widget.clip.title, style: theme.textTheme.titleLarge),
        if (widget.angleUnavailable) const Text('角度を保存できませんでした。'),
        if (preview != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                preview,
                width: double.infinity,
                height: 120,
                fit: BoxFit.cover,
                cacheWidth: 480,
                semanticLabel: '共有する画角のプレビュー',
                errorBuilder: (context, error, stack) =>
                    const SizedBox.shrink(),
              ),
            ),
          ),
        if (widget.position case final position?)
          RadioGroup<_ShareTarget>(
            groupValue: _target,
            onChanged: _select,
            child: Column(
              children: [
                if (widget.view != null)
                  RadioListTile<_ShareTarget>(
                    value: _ShareTarget.angle,
                    enabled: !_busy,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('この角度'),
                    subtitle: Text(sharedPositionLabel(position)),
                  ),
                RadioListTile<_ShareTarget>(
                  value: _ShareTarget.moment,
                  enabled: !_busy,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('この瞬間'),
                  subtitle: Text('${sharedPositionLabel(position)}から動画を開く'),
                ),
                RadioListTile<_ShareTarget>(
                  value: _ShareTarget.start,
                  enabled: !_busy,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('動画の先頭'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _busy || invalidNote
              ? null
              : () => _run(copy: !deviceFirst),
          icon: Icon(primary.icon),
          label: Text(primary.label),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _busy || invalidNote
              ? null
              : () => _run(copy: deviceFirst),
          icon: Icon(secondary.icon),
          label: Text(secondary.label),
        ),
        if (_target != _ShareTarget.start) ...[
          TextField(
            enabled: !_busy,
            maxLength: 140,
            decoration: InputDecoration(
              labelText: '見どころを一言（任意）',
              hintText: '奥の二人が目を合わせる瞬間を見て',
              helperText: '一言は共有リンクを開いた人にも表示されます',
              errorText: invalidNote ? '一行の短い文章にしてください' : null,
            ),
            onChanged: (_) => setState(() {
              _publishedId = null;
              _manualCopy = null;
              _message = null;
            }),
            controller: _discoveryController,
          ),
          TextButton.icon(
            onPressed: _busy || invalidNote
                ? null
                : () => _run(copy: true, includeMessage: true),
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('メッセージとリンクをコピー'),
          ),
          if (widget.account != null && widget.parent != null)
            CheckboxListTile(
              title: const Text('開いた発見への返信にする'),
              value: _reply,
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                      _reply = v == true;
                      _manualCopy = null;
                      _publishedId = null;
                      _message = null;
                    }),
            ),
          if (widget.account != null)
            TextButton.icon(
              onPressed:
                  _busy ||
                      invalidNote ||
                      _publishedId != null ||
                      _discoveryController.text.trim().isEmpty
                  ? null
                  : _publish,
              icon: const Icon(Icons.add_comment_outlined),
              label: Text(
                widget.parent != null && _reply ? 'この視点で返信' : 'この場面のコメントに公開',
              ),
            ),
        ],
        if (_target == _ShareTarget.angle && widget.captureImage != null) ...[
          if (image != null && image.canShare(widget.clip.title, _link))
            OutlinedButton.icon(
              onPressed: _busy || invalidNote
                  ? null
                  : () => _run(copy: false, image: image),
              icon: const Icon(Icons.image_outlined),
              label: const Text('画像とリンクを共有'),
            )
          else if (_pendingImage != null && !_busy)
            const Text('画像を準備中…'),
          TextButton.icon(
            onPressed: _busy ? null : _saveImage,
            icon: const Icon(Icons.download_outlined),
            label: const Text('画像を保存'),
          ),
        ],
        if (_message != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _message!,
                style: TextStyle(
                  color: _manualCopy != null
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
              ),
            ),
          ),
        if (_manualCopy case final text?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SelectableText(
              text,
              key: const Key('share-link'),
              style: theme.textTheme.bodyMedium,
            ),
          ),
      ],
    );
  }
}
