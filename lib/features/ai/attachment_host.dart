part of 'assistant.dart';

enum _AttachmentSource { camera, photos, files, library }

const _attachmentLimit = maxChatAttachments;

extension _AttachmentHost on _AssistantState {
  void _clearAttachments() {
    _attachmentDraft++;
    _items.clear();
  }

  // 系统相机可能让应用暂时退到后台。返回时只接受原会话、接口和草稿的结果。
  bool Function() _attachmentTarget() {
    final draft = _attachmentDraft;
    final access = _accessEpoch;
    final owner = session;
    final provider = endpoint;
    return () =>
        mounted &&
        widget.active &&
        term.id == termId &&
        draft == _attachmentDraft &&
        access == _accessEpoch &&
        identical(session, owner) &&
        endpoint == provider;
  }

  bool _canAddAttachment() {
    if (!mounted || busy) return false;
    if (_remainingAttachments > 0) return true;
    notice('最多添加 $_attachmentLimit 个附件，请先移除一个');
    return false;
  }

  void attach() {
    if (_photosOpen) {
      final drawer = _drawerKey.currentState;
      drawer == null ? _closePhotos() : drawer.close();
      return;
    }
    if (_canAddAttachment()) toggleMenu(_ComposerMenu.attachments);
  }

  Widget attachmentMenu() => AiMenuPanel<_AttachmentSource>(
    key: const ValueKey('guga-attachment-menu'),
    title: !external && _shown.isEmpty
        ? '工具与附件'
        : _shown.isEmpty
        ? '最多 $_attachmentLimit 个附件'
        : '还可添加 $_remainingAttachments 个附件',
    onSelected: pickAttachment,
    entries: [
      if (!external) ...[
        const AiMenuEntry(
          _AttachmentSource.camera,
          '相机',
          Icons.photo_camera_outlined,
        ),
        const AiMenuEntry(
          _AttachmentSource.photos,
          '照片',
          Icons.photo_outlined,
          trailing: '单图限 4 MB',
        ),
        null,
      ],
      AiMenuEntry(
        _AttachmentSource.files,
        '文件',
        Icons.insert_drive_file_outlined,
        trailing: external ? '仅限文本' : '文档 8 MB · 图片 4 MB',
      ),
      if (!external && library != null)
        const AiMenuEntry(
          _AttachmentSource.library,
          '资料库',
          Icons.folder_open_rounded,
        ),
    ],
  );

  Future<void> pickAttachment(_AttachmentSource source) async {
    closeMenu();
    if (!_canAddAttachment()) return;
    try {
      if (source == _AttachmentSource.files) return await attachFiles();
      if (source == _AttachmentSource.library) return await pickFromLibrary();
      if (source == _AttachmentSource.photos && aiBuiltinEnabled) {
        return _openPhotos();
      }
      await _pickSystemImages(source == _AttachmentSource.camera);
    } catch (_) {
      notice('无法读取图片');
    }
  }

  /// 系统相机或系统选图器。抽屉里的「拍照」和无相册权限时走这里。
  Future<void> _pickSystemImages(bool camera) async {
    final current = _attachmentTarget();
    try {
      final picker = photoPicker();
      final shots = camera
          ? [
              ?await picker.pickImage(
                source: ImageSource.camera,
                maxWidth: 2048,
                maxHeight: 2048,
                imageQuality: 85,
              ),
            ]
          : await picker.pickMultiImage(
              maxWidth: 2048,
              maxHeight: 2048,
              imageQuality: 85,
              limit: _remainingAttachments,
            );
      for (final x in shots) {
        if (!current() || !_canAddAttachment()) return;
        final bytes = await x.readAsBytes();
        if (!current() || !_canAddAttachment()) return;
        final ext = x.name.split('.').last.toLowerCase();
        final mime = switch (ext) {
          'png' => 'png',
          'webp' => 'webp',
          _ => 'jpeg',
        };
        if (bytes.length > 4 * 1024 * 1024) {
          notice('单张图片不能超过 4 MB');
          break;
        }
        await _addReady((
          name: x.name,
          image: bytes,
          mime: mime,
          content: null,
          view: null,
        ));
      }
    } on PlatformException catch (e) {
      if (!current()) return;
      notice(
        e.code.contains('access_denied')
            ? '没有${camera ? '相机' : '照片'}权限，请到系统设置里允许'
            : '无法读取图片',
      );
    } catch (_) {
      if (current()) notice('无法读取图片');
    }
  }

  /// 粘贴或分享进来的图：先占位转圈，原生端压缩好再就绪。
  void _importImages({List<String> tokens = const [], Uint8List? raw}) {
    if (!mounted) return;
    if (external || endpoint == null) {
      notice('内置 AI 可用时才能发送图片');
      return;
    }
    final count = raw != null ? 1 : tokens.length;
    final room = _remainingAttachments;
    if (room <= 0) {
      notice('最多添加 $_attachmentLimit 个附件，请先移除一个');
      return;
    }
    if (count > room) notice('最多添加 $_attachmentLimit 个附件，只加入前 $room 张');
    final added = [
      if (raw != null)
        ComposerItem(
          key: const Uuid().v4(),
          raw: raw,
          state: AttachmentState.working,
        )
      else
        for (final t in tokens.take(room))
          ComposerItem(
            key: const Uuid().v4(),
            source: t,
            state: AttachmentState.working,
          ),
    ];
    if (added.isEmpty) return;
    setState(() {
      _items.addAll(added);
      typing = true;
    });
    for (final item in added) {
      _process(item);
    }
  }

  Future<void> _pasteImage() async {
    if (!_canAddAttachment()) return;
    final current = _attachmentTarget();
    final token = await ImageImport.clipboardImage();
    if (!current() || !_canAddAttachment()) return;
    if (token == null) {
      notice('剪贴板里没有图片');
      return;
    }
    _importImages(tokens: [token]);
  }

  /// 读出图片尺寸并分配本机编号，发送后按编号加密保存。
  Future<void> _addReady(ChatAttachment file, {Uint8List? original}) async {
    final current = _attachmentTarget();
    var value = file;
    if (file.image case final bytes?) {
      var w = 0, h = 0;
      try {
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        final d = await ui.ImageDescriptor.encoded(buffer);
        w = d.width;
        h = d.height;
        d.dispose();
        buffer.dispose();
      } catch (_) {}
      value = (
        name: file.name,
        image: bytes,
        mime: file.mime,
        content: file.content,
        view: w > 0 && h > 0
            ? (id: const Uuid().v4(), width: w, height: h)
            : null,
      );
    }
    if (!current() || !_canAddAttachment()) return;
    if (value.pageCount + 1 > _remainingAttachments) {
      notice('附件和 PDF 页图合计最多 $_attachmentLimit 个，请减少后再选');
      return;
    }
    // 首次记忆提示会挡住草稿中调整 PDF 发送范围的入口。
    if (original != null) _dismissMemoryGuide();
    _lastPdfLesson = null;
    setState(
      () => _items.add(
        ComposerItem.ready(
          value,
          key: const Uuid().v4(),
          pdf: original == null
              ? null
              : (original: original, whole: value.wholePdf!),
        ),
      ),
    );
  }

  // ───────────────────────── 选图抽屉 ─────────────────────────

  double _drawerHeight(double height, double safeBottom) {
    final fallback = 280 + safeBottom;
    final h = _keyboardMemory > 120 ? _keyboardMemory : fallback;
    return h.clamp(240.0, math.max(240.0, height * .55));
  }

  void _openPhotos() {
    if (_photosOpen || !mounted) return;
    final view = View.of(context);
    final keyboard = view.viewInsets.bottom / view.devicePixelRatio;
    dismissPetSpeech();
    sawKeyboard = false;
    setState(() {
      _photosOpen = true;
      _photosYield = false;
      _photosInstant = keyboard > 120;
      typing = true;
      _menu = null;
    });
    if (focus.hasFocus) focus.unfocus();
    // 有键盘时抽屉直接挂载到半屏位置，不经过动画，控制器不会发出首个高度通知。
    if (_photosInstant) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _photosOpen) _onSheet();
      });
    }
  }

  void _closePhotos() {
    if (!_photosOpen || !mounted) return;
    final yielded = _photosYield;
    setState(() {
      _photosOpen = false;
      _photosYield = false;
      // 换成键盘时留在输入状态；直接关掉抽屉则回到底栏。
      if (docked &&
          !yielded &&
          !focus.hasFocus &&
          (_petStanding || input.text.isEmpty)) {
        typing = _items.isNotEmpty && !_petStanding;
      }
    });
    _sheetPx.value = 0;
  }

  /// 点输入框换成键盘：抽屉先留着垫底，键盘升到同样高度再撤，输入框不跳。
  void _yieldPhotos() {
    if (!_photosOpen || _photosYield) return;
    setState(() => _photosYield = true);
    Timer(const Duration(milliseconds: 700), () {
      if (mounted && _photosYield) _closePhotos();
    });
  }

  void _onSheet() {
    if (!_sheet.isAttached) return;
    _sheetPx.value = _sheet.size * _sheetSpace;
  }

  bool _togglePhoto(PhotoItem photo, Uint8List? thumb, Rect? from) {
    final existing = _items
        .where((i) => !i.leaving && i.photo?.id == photo.id)
        .firstOrNull;
    if (existing != null) {
      _removeItem(existing);
      return true;
    }
    if (_remainingAttachments <= 0) return false;
    final item = ComposerItem(
      key: const Uuid().v4(),
      photo: photo,
      thumb: thumb,
      state: AttachmentState.working,
    );
    setState(() => _items.add(item));
    if (from != null) _fly(item, from);
    _process(item);
    return true;
  }

  Future<void> _process(ComposerItem item) async {
    if (!item.encoded) return;
    final photo = item.photo;
    final generation = ++item.generation;
    final original = _originalImages;
    if (item.state != AttachmentState.working) {
      setState(() => item.state = AttachmentState.working);
    }
    if (photo != null) item.thumb ??= await _thumbs.of(photo);
    ({Uint8List bytes, int width, int height})? out;
    try {
      out = photo != null
          ? await exportPhoto(_photoLibrary, photo, original: original)
          : await ImageImport.read(
              token: item.source,
              bytes: item.raw,
              original: original,
            );
    } catch (_) {
      out = null;
    }
    if (!mounted ||
        generation != item.generation ||
        item.leaving ||
        !_items.contains(item)) {
      return;
    }
    setState(() {
      if (out == null) {
        item.state = AttachmentState.failed;
        return;
      }
      item.thumb ??= out.bytes;
      item.data = (
        name: 'IMG_${item.key.substring(0, 8)}.jpg',
        image: out.bytes,
        mime: 'jpeg',
        content: null,
        view: (id: const Uuid().v4(), width: out.width, height: out.height),
      );
      item.state = AttachmentState.ready;
    });
  }

  void _setOriginal(bool value) {
    setState(() => _originalImages = value);
    for (final item in _shown) {
      if (item.encoded) {
        item.data = null;
        item.state = AttachmentState.working;
        _process(item);
      }
    }
    notice(value ? '原图：长边最大 4096，体积更大' : '已改回压缩发送');
  }

  void _removeItem(ComposerItem item) {
    if (item.leaving) return;
    HapticFeedback.selectionClick();
    setState(() => item.leaving = true);
    final calm = MediaQuery.disableAnimationsOf(context);
    Timer(Duration(milliseconds: calm ? 0 : 170), () {
      if (mounted) setState(() => _items.remove(item));
    });
  }

  void _reorderItems(int from, int to) {
    final shown = _shown;
    if (from < 0 || from >= shown.length || to < 0 || to >= shown.length) {
      return;
    }
    setState(() {
      final moved = shown.removeAt(from);
      shown.insert(to, moved);
      _items
        ..removeWhere((i) => !i.leaving)
        ..addAll(shown);
    });
  }

  Future<void> _editPdf(ComposerItem item) async {
    final pdf = item.pdf!;
    final file = item.data!;
    final current = _attachmentTarget();
    bool active() =>
        current() && !busy && _shown.contains(item) && item.data == file;
    final selection = await pickPdfPages(
      context,
      original: pdf.original,
      document: file.content as SelectedDocument,
      active: active,
      limit: (_remainingAttachments + file.pageCount).clamp(
        0,
        maxPdfPageImages,
      ),
    );
    if (selection == null || !active()) return;
    final content = selection.whole
        ? pdf.whole
        : pdf.whole.withPageImages(selection.images);
    setState(() {
      item.data = (
        name: file.name,
        content: content,
        image: null,
        mime: null,
        view: null,
      );
    });
  }

  void _openItem(ComposerItem item) {
    if (item.pdf != null) {
      unawaited(_editPdf(item));
      return;
    }
    final images = [
      for (final i in _shown)
        if (i.image) i,
    ];
    final start = images.indexOf(item);
    if (start < 0) return;
    ImageViewer.show(
      context,
      images: [for (final i in images) Future.value(i.data?.image ?? i.thumb)],
      start: start,
      onRemove: (index) {
        if (index < images.length) _removeItem(images[index]);
      },
    );
  }

  /// 选中的图从格子飞进输入框，落地前目标位置先隐藏。
  void _fly(ComposerItem item, Rect from) {
    final thumb = item.thumb;
    final overlay = Overlay.maybeOf(context);
    if (thumb == null || overlay == null) return;
    setState(() => item.flying = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final box = item.anchor.currentContext?.findRenderObject() as RenderBox?;
      if (!mounted || box == null || !box.attached) {
        if (mounted) setState(() => item.flying = false);
        return;
      }
      final to = box.localToGlobal(Offset.zero) & box.size;
      final c = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 300),
      );
      final curve = CurvedAnimation(
        parent: c,
        curve: const Cubic(.3, .8, .3, 1),
      );
      late final OverlayEntry entry;
      entry = OverlayEntry(
        builder: (_) => AnimatedBuilder(
          animation: curve,
          builder: (_, _) {
            final r = Rect.lerp(from, to, curve.value)!;
            return Positioned.fromRect(
              rect: r,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4 + 11 * curve.value),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x40000000),
                        blurRadius: 22,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4 + 11 * curve.value),
                    child: Image.memory(thumb, fit: BoxFit.cover),
                  ),
                ),
              ),
            );
          },
        ),
      );
      overlay.insert(entry);
      c.forward().whenComplete(() {
        entry.remove();
        c.dispose();
        if (mounted) setState(() => item.flying = false);
      });
    });
  }

  /// 发出时把图片按编号存下，气泡和查看器随后按编号读取。
  void _keepImages(List<ChatAttachment> sent) {
    for (final f in sent) {
      final view = f.view, bytes = f.image;
      if (view == null || bytes == null) continue;
      // 重发沿用原编号，本机已有就不再写一遍。
      if (_imageCache.containsKey(view.id)) continue;
      _imageCache[view.id] = Future.value(bytes);
      if (incognito) {
        _volatileImages[view.id] = bytes;
      } else {
        unawaited(
          storage.saveImage(view.id, bytes).catchError((Object _) {
            if (mounted) notice('图片未能保存到本机');
          }),
        );
      }
    }
  }

  /// 编辑或重发时读回原图，沿用原编号，不重复保存。读不到的跳过。
  Future<List<ChatAttachment>> _restoreImages(List<ChatImageRef> refs) async {
    final out = <ChatAttachment>[];
    final temporary = incognito;
    for (final ref in refs) {
      // 气泡的显示缓存可能比本机文件活得更久，重发前重新核对。
      final bytes = temporary
          ? _volatileImages[ref.id]
          : await storage.readImage(ref.id);
      if (bytes == null || bytes.isEmpty) continue;
      out.add((
        name: 'IMG_${out.length + 1}.jpg',
        image: bytes,
        mime: _sniffMime(bytes),
        content: null,
        view: ref,
      ));
    }
    return out;
  }

  static String _sniffMime(Uint8List b) {
    if (b.length > 8 && b[0] == 0x89 && b[1] == 0x50) return 'png';
    if (b.length > 12 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42) {
      return 'webp';
    }
    return 'jpeg';
  }

  Future<Uint8List?> _image(String id) => _imageCache.putIfAbsent(
    id,
    () => _volatileImages.containsKey(id)
        ? Future.value(_volatileImages[id])
        : storage.readImage(id),
  );

  Future<void> attachFiles() async {
    final current = _attachmentTarget();
    bool active() => current() && !busy && _remainingAttachments > 0;
    try {
      await pickChatFiles(
        external: external,
        remaining: _remainingAttachments,
        active: active,
        onPdf: (file, original) => _addReady(file, original: original),
        onFile: _addReady,
        notice: notice,
      );
    } catch (_) {
      if (current()) notice('无法读取附件，请检查文件和权限');
    }
  }
}
