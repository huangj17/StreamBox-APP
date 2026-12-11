import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/magnet/magnet_settings.dart';
import '../../data/magnet/magnet_source_adapter.dart';
import '../../data/private_media/adapters.dart';
import '../../data/private_media/media_server.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../../data/private_media/store.dart';
import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../settings/settings_kit.dart';

typedef PrivateLoginAdapterFactory =
    PrivateAdapter Function(PrivateConnection, String);

String privateKindLabel(PrivateKind kind) => switch (kind) {
  PrivateKind.webdav => 'WebDAV',
  PrivateKind.jellyfin => 'Jellyfin',
  PrivateKind.emby => 'Emby',
  PrivateKind.magnet => '磁力索引',
};

/// 这台设备上能新建的配置源类型（磁力索引只在电脑上，播放靠内置引擎）
List<PrivateKind> privateKindsOnThisDevice() => [
  for (final kind in PrivateKind.values)
    if (kind != PrivateKind.magnet || MagnetSupport.platformSupported) kind,
];

/// 新建或编辑私人连接（认证并保存），设置 › 配置源的私人服务器分页使用。
///
/// 保存成功返回保存后的连接编号：编辑时换了服务器或账号，编号会变（原连接在
/// 本机的记录随之移除）。取消、失败返回 null。[kind] 为新建时预选的类型。
Future<String?> showPrivateConnectionEditor(
  BuildContext context,
  WidgetRef ref, {
  PrivateConnection? old,
  PrivateKind? kind,
  String? title,
  PrivateLoginAdapterFactory createAdapter = createPrivateAdapter,
}) async {
  final store = ref.read(privateStoreProvider);
  final revision = ref.read(privateSourceRevisionProvider.notifier);
  final route = ModalRoute.of(context);
  String? savedId;
  try {
    final previous = old == null ? null : await store.accessForEdit(old);
    if (!context.mounted || route?.isCurrent == false) return null;
    final saved = await showSbSheet<bool>(
      context,
      width: setSheetWidth(context, 900),
      builder: (_) => _Editor(
        old: previous?.$1 ?? old,
        initialKind: kind,
        title: title,
        // A lost envelope has no recoverable path. Never silently substitute
        // the display origin: ask for the URL and match its saved root ID.
        initialAddress: previous?.$1.base.toString() ?? '',
        previousSecret: previous?.$2,
        matchesExisting: old == null
            ? null
            : (c) => store.matchesAccount(old, c),
        createAdapter: createAdapter,
        save: (c, secret) async {
          if (old == null) {
            await store.add(c, secret);
          } else {
            await store.replace(old, c, secret);
          }
          savedId = c.id;
          revision.state++;
        },
      ),
    );
    return saved == true ? savedId : null;
  } catch (_) {
    if (context.mounted && route?.isCurrent != false) {
      SbToast.show('无法读取连接信息，请检查设备安全存储后重试', tone: SbTone.bad);
    }
    return null;
  }
}

/// 断开并删除私人连接前的确认
Future<bool> confirmRemovePrivateConnection(
  BuildContext context,
  PrivateConnection c,
) => showSetConfirm(
  context,
  title: '断开连接？',
  lead: '将移除「${c.name}」的本机凭证、播放记录和收藏，不影响服务器上的内容。',
  confirmLabel: '断开并删除',
  cancelLabel: '保留连接',
  destructive: true,
);

class _Editor extends StatefulWidget {
  const _Editor({
    required this.old,
    this.initialKind,
    this.title,
    this.previousSecret,
    this.initialAddress,
    this.matchesExisting,
    required this.createAdapter,
    required this.save,
  });
  final PrivateConnection? old;
  final PrivateKind? initialKind;
  final String? title;
  final String? previousSecret;
  final String? initialAddress;
  final bool Function(PrivateConnection)? matchesExisting;
  final PrivateLoginAdapterFactory createAdapter;
  final Future<void> Function(PrivateConnection, String) save;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late PrivateKind _kind =
      widget.old?.kind ?? widget.initialKind ?? PrivateKind.webdav;
  // 自动起的名称（留空时填的主机名）编辑时仍显示为空：重新认证后换成服务器名称
  late final _name = TextEditingController(
    text: widget.old == null || widget.old!.name == widget.old!.base.host
        ? ''
        : widget.old!.name,
  );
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
  // 密码框里的眼睛，不在上下移动的 [_nodes] 里：密码框按右键过去
  final _revealNode = FocusNode(debugLabel: 'private:form:reveal');
  bool _reveal = false;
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
    _revealNode.dispose();
    super.dispose();
  }

  bool get _current => mounted && ModalRoute.of(context)?.isCurrent == true;

  /// 磁力索引不用账号：只填名称和地址
  bool get _account => _kind != PrivateKind.magnet;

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
    final name = _name.text.trim();
    final username = _account ? _username.text.trim() : '';
    final raw = _address.text.trim();
    var uri = Uri.tryParse(raw);
    String? error;
    if (uri == null ||
        !PrivateStore.validBase(uri) ||
        RegExp(r'[\s\\]').hasMatch(raw)) {
      error = '请输入完整的 HTTP(S) 服务器地址，不包含账号、查询参数或片段。';
    } else if (!_account) {
      // 地址常带着接口路径：存索引站的根地址
      uri = magnetIndexRoot(uri);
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
      final (userId, secret) = await attempt.login(
        _account ? _password.text : '',
      );
      if (!_current || !identical(_auth, attempt)) return;
      final reassigned = sameEndpoint && old.userId != userId;
      final serverName = switch (attempt) {
        final NamedPrivateServer server => server.serverName,
        _ => null,
      };
      final c = PrivateConnection(
        id: reassigned ? PrivateStore.newId() : draft.id,
        // 名称留空：用服务器自己的名称，没有就用主机名
        name: name.isEmpty ? serverName ?? base.host : name,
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
    } catch (error) {
      // 界面上只给概括的提示，具体原因（如钥匙串的 OSStatus）打到调试控制台
      if (kDebugMode) {
        debugPrint('私人连接${_saving ? '保存' : '认证'}失败：$error');
      }
      if (_current && identical(_auth, attempt)) {
        setState(
          () => _error = _saving
              ? '保存失败，原连接未更改。请检查设备安全存储后重试。'
              : _account
              ? '连接或认证失败。请检查服务器地址、账号和密码后重试。'
              : '连不上索引服务器。请检查地址，确认索引站正在运行。',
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
    final onReveal = _revealNode.hasPrimaryFocus;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowLeft) {
      // 密码框光标在末尾时按右键到眼睛上；眼睛上按左键回密码框
      final password = _nodes[4];
      final selection = _password.selection;
      final toReveal =
          key == LogicalKeyboardKey.arrowRight &&
          password.hasPrimaryFocus &&
          selection.isCollapsed &&
          selection.baseOffset == _password.text.length;
      final back = key == LogicalKeyboardKey.arrowLeft && onReveal;
      if (!toReveal && !onReveal) return KeyEventResult.ignored;
      if (event is KeyDownEvent) {
        if (toReveal) _revealNode.requestFocus();
        if (back) password.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final i = onReveal ? 4 : _nodes.indexWhere((node) => node.hasPrimaryFocus);
    if (i < 0) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      var next = key == LogicalKeyboardKey.arrowDown
          ? (i + 1).clamp(0, 5)
          : (i - 1).clamp(0, 4);
      // 磁力索引没有用户名和密码两栏
      if (!_account && (next == 3 || next == 4)) {
        next = key == LogicalKeyboardKey.arrowDown ? 5 : 2;
      }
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
    Widget? trailing,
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
          trailing: trailing,
          onChanged: (_) => _changed(),
          textInputAction: index == 4
              ? TextInputAction.done
              : TextInputAction.next,
          // 磁力索引的地址栏下面直接是保存按钮
          onSubmitted: (_) =>
              _nodes[!_account && index == 2 ? 5 : index + 1].requestFocus(),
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
                title: widget.title ?? (widget.old == null ? '新建连接' : '编辑连接'),
                lead: !_account
                    ? '填影视索引站的地址，HTTP、HTTPS 和局域网地址都可以。只在电脑上可以播放。'
                    : widget.old == null
                    ? '凭证仅保存在本机；请优先使用 HTTPS。'
                    : '重新输入凭证以认证。更换账号或服务器会移除原连接在本机的收藏和记录。',
              ),
              SbSettingRow(
                title: '服务器类型',
                trailing: SbValueTrailing(privateKindLabel(_kind)),
                focusNode: _nodes[0],
                autofocus: true,
                onPressed: () {
                  if (_saving) return;
                  showSetChoice<PrivateKind>(
                    context,
                    title: '服务器类型',
                    options: privateKindsOnThisDevice(),
                    selected: _kind,
                    labelOf: privateKindLabel,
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
                        hint: _account
                            ? 'https://nas.example.com/media/'
                            : 'http://192.168.1.10:4000',
                        keyboard: TextInputType.url,
                      ),
                      if (_account) ...[
                        _field(3, '用户名', _username),
                        _field(
                          4,
                          '密码',
                          _password,
                          obscure: !_reveal,
                          trailing: SetRevealToggle(
                            focusNode: _revealNode,
                            revealed: _reveal,
                            onToggle: () => setState(() => _reveal = !_reveal),
                          ),
                        ),
                      ],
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
                        ? (_account ? '正在认证…' : '正在连接…')
                        : (_account ? '认证并保存' : '连接并保存'),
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
