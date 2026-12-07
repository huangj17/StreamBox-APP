import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/private_media/adapters.dart';
import '../../data/private_media/media_server.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../../data/private_media/store.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../settings/settings_kit.dart';

typedef PrivateLoginAdapterFactory =
    PrivateAdapter Function(PrivateConnection, String);

String _label(PrivateKind kind) => switch (kind) {
  PrivateKind.webdav => 'WebDAV',
  PrivateKind.jellyfin => 'Jellyfin',
  PrivateKind.emby => 'Emby',
};

class PrivateConnectionsScreen extends ConsumerStatefulWidget {
  const PrivateConnectionsScreen({
    super.key,
    this.createAdapter = createPrivateAdapter,
  });
  final PrivateLoginAdapterFactory createAdapter;

  @override
  ConsumerState<PrivateConnectionsScreen> createState() => _ScreenState();
}

class _ScreenState extends ConsumerState<PrivateConnectionsScreen> {
  final _add = FocusNode(debugLabel: 'private:add');
  bool _changing = false;

  @override
  void dispose() {
    _add.dispose();
    super.dispose();
  }

  Future<void> _select(String? id) async {
    if (_changing) return;
    _changing = true;
    final revision = ref.read(privateSourceRevisionProvider.notifier);
    try {
      await ref.read(privateStoreProvider).select(id);
      revision.state++;
      if (mounted && ModalRoute.of(context)?.isCurrent == true) context.go('/');
    } catch (_) {
      if (mounted) SbToast.show('切换失败，请重试', tone: SbTone.bad);
    } finally {
      _changing = false;
    }
  }

  Future<void> _edit([PrivateConnection? old]) async {
    if (_changing) return;
    final store = ref.read(privateStoreProvider);
    final revision = ref.read(privateSourceRevisionProvider.notifier);
    final route = ModalRoute.of(context);
    bool? saved;
    _changing = true;
    try {
      final previous = old == null ? null : await store.accessForEdit(old);
      if (!mounted || route?.isCurrent == false) return;
      saved = await showSbSheet<bool>(
        context,
        width: 900,
        builder: (_) => _Editor(
          old: previous?.$1 ?? old,
          // A lost envelope has no recoverable path. Never silently substitute
          // the display origin: ask for the URL and match its saved root ID.
          initialAddress: previous?.$1.base.toString() ?? '',
          previousSecret: previous?.$2,
          matchesExisting: old == null
              ? null
              : (c) => store.matchesAccount(old, c),
          createAdapter: widget.createAdapter,
          save: (c, secret) async {
            if (old == null) {
              await store.add(c, secret);
            } else {
              await store.replace(old, c, secret);
            }
            revision.state++;
          },
        ),
      );
    } catch (_) {
      if (mounted && route?.isCurrent != false) {
        SbToast.show('无法读取连接信息，请检查设备安全存储后重试', tone: SbTone.bad);
      }
      return;
    } finally {
      _changing = false;
    }
    if (!mounted || saved != true) return;
    // The edit button disappears if authentication yielded a different user.
    if (old == null || !store.connections.any((c) => c.id == old.id)) {
      _add.requestFocus();
    }
    SbToast.show('连接已保存', tone: SbTone.ok);
  }

  Future<void> _remove(PrivateConnection c) async {
    if (_changing) return;
    final yes = await showSetConfirm(
      context,
      title: '断开连接？',
      lead: '将移除「${c.name}」的本机凭证、播放记录和收藏，不影响服务器上的内容。',
      confirmLabel: '断开并删除',
      cancelLabel: '保留连接',
      destructive: true,
    );
    if (!yes || !mounted || _changing) return;
    _changing = true;
    final revision = ref.read(privateSourceRevisionProvider.notifier);
    try {
      await ref.read(privateStoreProvider).remove(c.id);
      revision.state++;
      if (mounted) _add.requestFocus();
    } catch (_) {
      if (mounted) SbToast.show('无法移除连接，请重试', tone: SbTone.bad);
    } finally {
      _changing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(privateSourceRevisionProvider);
    final connections = ref.watch(privateStoreProvider).connections;
    final selected = ref.watch(activePrivateConnectionProvider)?.id;
    final compact = context.design.compact;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 24 : SbSize.safeX,
            vertical: compact ? 24 : SbSize.safeY,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1400),
              child: Glass(
                dark: true,
                radius: 40,
                child: SingleChildScrollView(
                  padding: EdgeInsets.all(compact ? 28 : 48),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SetHeader(
                        title: '私人服务器',
                        lead: '选择一个连接即可回到首页，浏览这个账号的媒体库。',
                      ),
                      Wrap(
                        spacing: 20,
                        runSpacing: 12,
                        children: [
                          SbButton(
                            label: '新建连接',
                            icon: Icons.add_rounded,
                            primary: true,
                            autofocus: true,
                            focusNode: _add,
                            onPressed: _edit,
                          ),
                          SbButton(
                            label: '返回',
                            icon: Icons.chevron_left_rounded,
                            onPressed: () => context.canPop()
                                ? context.pop()
                                : context.go('/'),
                          ),
                        ],
                      ),
                      const SetGroupTitle('可用片源'),
                      SetGroup(
                        children: [
                          SbOptionRow(
                            title: '公共片源',
                            subtitle: '使用已配置的公共站点',
                            icon: Icons.public_rounded,
                            selected: selected == null,
                            debugLabel: 'private:public',
                            onPressed: () => _select(null),
                          ),
                          for (final c in connections)
                            Row(
                              key: ValueKey(c.id),
                              children: [
                                Expanded(
                                  child: SbOptionRow(
                                    title: c.name,
                                    subtitle:
                                        '${_label(c.kind)} · ${c.username.isEmpty ? c.base.host : '${c.username} @ ${c.base.host}'}',
                                    icon: Icons.dns_outlined,
                                    selected: c.id == selected,
                                    debugLabel: 'private:use:${c.id}',
                                    onPressed: () => _select(c.id),
                                  ),
                                ),
                                SbRoundButton(
                                  icon: Icons.edit_outlined,
                                  tooltip: '编辑连接',
                                  debugLabel: 'private:edit:${c.id}',
                                  onPressed: () => _edit(c),
                                ),
                                const SizedBox(width: 8),
                                SbRoundButton(
                                  icon: Icons.link_off_rounded,
                                  tooltip: '断开并删除',
                                  debugLabel: 'private:remove:${c.id}',
                                  onPressed: () => _remove(c),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor({
    required this.old,
    this.previousSecret,
    this.initialAddress,
    this.matchesExisting,
    required this.createAdapter,
    required this.save,
  });
  final PrivateConnection? old;
  final String? previousSecret;
  final String? initialAddress;
  final bool Function(PrivateConnection)? matchesExisting;
  final PrivateLoginAdapterFactory createAdapter;
  final Future<void> Function(PrivateConnection, String) save;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late PrivateKind _kind = widget.old?.kind ?? PrivateKind.webdav;
  late final _name = TextEditingController(text: widget.old?.name);
  late final _address = TextEditingController(
    text: widget.initialAddress ?? widget.old?.base.toString(),
  );
  late final _username = TextEditingController(text: widget.old?.username);
  final _password = TextEditingController();
  final _nodes = [
    for (final field in [
      'kind',
      'name',
      'url',
      'username',
      'password',
      'save',
      'cancel',
    ])
      FocusNode(debugLabel: 'private:form:$field'),
  ];
  String? _error;
  PrivateAdapter? _auth;
  bool _saving = false;

  @override
  void dispose() {
    _abandon();
    for (final c in [_name, _address, _username, _password]) {
      c.dispose();
    }
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;

  void _abandon() {
    // Let an in-flight Jellyfin login finish on its own bounded transport.
    // Closing it here can lose a token the server has already issued.
    if (_kind != PrivateKind.jellyfin) _auth?.close();
    _auth = null;
  }

  static Future<void> _discard(PrivateAdapter adapter, String? keep) async {
    try {
      if (adapter case final RevocableMediaSession session) {
        if (session.sessionToken.isNotEmpty && session.sessionToken != keep) {
          await session.logout();
        }
      }
    } catch (_) {
      // Best effort: the server may be offline or may already have expired it.
    } finally {
      adapter.close();
    }
  }

  void _changed() {
    if (_saving || (_auth == null && _error == null)) return;
    setState(() {
      _abandon();
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_auth != null || _saving) return;
    final old = widget.old;
    final oldToken = widget.previousSecret;
    final createAdapter = widget.createAdapter;
    final name = _name.text.trim(), username = _username.text.trim();
    final raw = _address.text.trim();
    final uri = Uri.tryParse(raw);
    String? error;
    if (uri == null ||
        !PrivateStore.validBase(uri) ||
        RegExp(r'[\s\\]').hasMatch(raw)) {
      error = '请输入完整的 HTTP(S) 服务器地址，不包含账号、查询参数或片段。';
    } else if (username.isEmpty &&
        (_kind != PrivateKind.webdav || _password.text.isNotEmpty)) {
      error = '请输入用户名；匿名 WebDAV 请同时留空用户名和密码。';
    } else if (_kind == PrivateKind.webdav && username.contains(':')) {
      error = 'WebDAV 基本认证的用户名不能包含冒号。';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final base = uri!;
    final kind = _kind;
    PrivateAdapter? attempt;
    var discardAttempt = true;
    try {
      // Check the configured root and login name first. The vault can match a
      // re-entered root without exposing it in the display snapshot.
      final sameEndpoint =
          old != null &&
          (widget.matchesExisting ?? (c) => PrivateStore.sameAccount(old, c))(
            PrivateConnection(
              id: old.id,
              name: name,
              kind: kind,
              base: base,
              username: username,
              userId: old.userId,
            ),
          );
      final draft = PrivateConnection(
        id: sameEndpoint ? old.id : PrivateStore.newId(),
        name: name.isEmpty ? base.host : name,
        kind: kind,
        base: base,
        username: username,
        // Jellyfin may invalidate the live token immediately when the same
        // DeviceId logs in, before we know the user ID or can commit locally.
        authDeviceId: kind == PrivateKind.jellyfin
            ? PrivateStore.newId()
            : sameEndpoint
            ? old.authDeviceId
            : null,
      );
      attempt = createAdapter(draft, '');
      setState(() {
        _auth = attempt;
        _error = null;
      });
      final (userId, secret) = await attempt.login(_password.text);
      if (!_current || !identical(_auth, attempt)) return;
      final reassigned = sameEndpoint && old.userId != userId;
      final c = PrivateConnection(
        id: reassigned ? PrivateStore.newId() : draft.id,
        name: draft.name,
        kind: draft.kind,
        base: draft.base,
        username: draft.username,
        userId: userId,
        // Keep the exact device used by this login, even when a reassigned
        // username requires a fresh local history/favorites namespace.
        authDeviceId: reassigned && draft.kind == PrivateKind.emby
            ? mediaServerDeviceId(draft)
            : draft.authDeviceId,
      );
      setState(() => _saving = true);
      await widget.save(c, secret);
      discardAttempt = false;
      if (old != null &&
          old.kind == PrivateKind.jellyfin &&
          oldToken != null &&
          oldToken.isNotEmpty &&
          oldToken != secret) {
        // The new generation is durable. A cleanup failure must never turn a
        // successful commit into a retry or revoke the newly published token.
        try {
          unawaited(_discard(createAdapter(old, oldToken), secret));
        } catch (_) {}
      }
      if (mounted && _current) Navigator.pop(context, true);
    } on PrivateCommitUncertain {
      // The vault write succeeded; an unreadable Hive pointer may already
      // reference the trial login. Revoking either token here could sign out
      // the account that survives recovery.
      discardAttempt = false;
      if (_current) {
        setState(() => _error = '无法确认保存结果。请重新打开应用后查看连接，新旧登录均未注销。');
      }
    } catch (_) {
      if (_current && identical(_auth, attempt)) {
        setState(
          () => _error = _saving
              ? '保存失败，原连接未更改。请检查设备安全存储后重试。'
              : '连接或认证失败。请检查服务器地址、账号和密码后重试。',
        );
      }
    } finally {
      final owned = identical(attempt, _auth);
      if (attempt != null) {
        if (discardAttempt && kind == PrivateKind.jellyfin) {
          unawaited(_discard(attempt, oldToken));
        } else if (owned || kind == PrivateKind.jellyfin) {
          attempt.close();
        }
      }
      if (owned) {
        _auth = null;
        if (mounted) setState(() => _saving = false);
      }
    }
  }

  KeyEventResult _move(FocusNode _, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final i = _nodes.indexWhere((node) => node.hasPrimaryFocus);
    if (i < 0) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      final next = key == LogicalKeyboardKey.arrowDown
          ? (i + 1).clamp(0, 5)
          : (i - 1).clamp(0, 4);
      if (key == LogicalKeyboardKey.arrowUp || i < 5) {
        _nodes[next].requestFocus();
      }
    }
    return KeyEventResult.handled;
  }

  Widget _field(
    int index,
    String label,
    TextEditingController controller, {
    String? hint,
    bool obscure = false,
    TextInputType? keyboard,
  }) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: SbText.sub),
        const SizedBox(height: 4),
        SetTextField(
          controller: controller,
          focusNode: _nodes[index],
          hint: hint,
          obscure: obscure,
          keyboardType: keyboard,
          onChanged: (_) => _changed(),
          textInputAction: index == 4
              ? TextInputAction.done
              : TextInputAction.next,
          onSubmitted: (_) => _nodes[index + 1].requestFocus(),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _move,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SbSheetHeader(
                title: widget.old == null ? '新建连接' : '编辑连接',
                lead: widget.old == null
                    ? '凭证仅保存在本机；请优先使用 HTTPS。'
                    : '重新输入凭证以认证。更换账号或服务器会移除原连接在本机的收藏和记录。',
              ),
              SbSettingRow(
                title: '服务器类型',
                trailing: SbValueTrailing(_label(_kind)),
                focusNode: _nodes[0],
                autofocus: true,
                onPressed: () {
                  if (_saving) return;
                  showSetChoice<PrivateKind>(
                    context,
                    title: '服务器类型',
                    options: PrivateKind.values,
                    selected: _kind,
                    labelOf: _label,
                    onSelected: (kind) {
                      _changed();
                      setState(() => _kind = kind);
                    },
                  );
                },
              ),
              // A pending login may be abandoned by editing fields or closing the
              // sheet. Only the short local commit locks the form.
              IgnorePointer(
                ignoring: _saving,
                child: ExcludeFocus(
                  excluding: _saving,
                  child: Column(
                    children: [
                      _field(1, '连接名称', _name, hint: '留空时使用服务器名称'),
                      _field(
                        2,
                        '服务器地址',
                        _address,
                        hint: 'https://nas.example.com/media/',
                        keyboard: TextInputType.url,
                      ),
                      _field(3, '用户名', _username),
                      _field(4, '密码', _password, obscure: true),
                    ],
                  ),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _error!,
                    style: SbText.sub.copyWith(color: SbColors.warn),
                  ),
                ),
              const SizedBox(height: 22),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 16,
                runSpacing: 10,
                children: [
                  SbButton(
                    label: '取消',
                    focusNode: _nodes[6],
                    onPressed: () {
                      if (!_saving) Navigator.pop(context);
                    },
                  ),
                  SbButton(
                    label: _saving
                        ? '正在保存…'
                        : _auth != null
                        ? '正在认证…'
                        : '认证并保存',
                    primary: true,
                    focusNode: _nodes[5],
                    onPressed: _submit,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
