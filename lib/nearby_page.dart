import 'dart:async';

import 'package:flutter/material.dart';

import 'features/workspaces/archives.dart';
import 'features/workspaces/workspace.dart';
import 'platform/nearby_bluetooth.dart';
import 'platform/nearby_schedule.dart';
import 'ui.dart';

/// 传入课表时发送，接收时仅把内存中的存档交给导入预览。
class NearbyPage extends StatefulWidget {
  const NearbyPage({
    super.key,
    this.term,
    this.createBluetooth = NearbyBluetooth.new,
  });

  final LocalTerm? term;
  final NearbyBluetooth Function() createBluetooth;

  @override
  State<NearbyPage> createState() => _NearbyPageState();
}

class _NearbyPageState extends State<NearbyPage> with WidgetsBindingObserver {
  final input = TextEditingController();
  NearbyBluetooth? transfer;
  String? error, message, code;
  double? progress;
  bool sent = false;
  DateTime? expires;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.term == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) start();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      transfer?.cancel('已暂停互传，请保持两台手机的咕嘎都在前台并重试');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    transfer?.cancel();
    input.dispose();
    super.dispose();
  }

  String get digits => input.text.replaceAll(RegExp(r'\s'), '');

  Future<void> start() async {
    if (transfer != null) return;
    FocusScope.of(context).unfocus();
    final current = widget.createBluetooth();
    final term = widget.term;
    setState(() {
      transfer = current;
      message = '正在准备蓝牙';
      progress = null;
      error = code = null;
    });
    final pin = term == null ? newNearbyCode() : digits;
    expires = DateTime.now().add(const Duration(minutes: 3));

    void status(NearbyStage stage, double? fraction) {
      if (!mounted || transfer != current) return;
      setState(() {
        code = stage == NearbyStage.waiting ? pin : null;
        message = stage.label;
        progress = fraction;
      });
    }

    try {
      if (term == null) {
        final data = await current.receive(pin, status);
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        // 接收页退出时保持当前内容，避免转场中短暂显示“重新接收”。
        transfer = null;
        Navigator.pop(
          context,
          ScheduleArchive('nearby', '蓝牙课表.guga.json', DateTime.now(), data),
        );
      } else {
        await current.send(term, pin, status);
        if (mounted) setState(() => sent = true);
      }
    } on FormatException catch (e) {
      error = e.message;
    } on TimeoutException {
      error = '连接超时，请打开蓝牙并让两台手机靠近后重试';
    } catch (_) {
      error = '蓝牙连接失败，请确认双方已打开蓝牙、允许附近设备权限，并重新接收';
    } finally {
      if (mounted && transfer == current) {
        setState(() {
          transfer = null;
          code = message = null;
          progress = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final term = widget.term;
    final pin = code;
    final busy = transfer != null;
    final editing = term != null && !busy && !sent;
    final ready = !editing || validNearbyCode(digits);
    final action = sent
        ? '完成'
        : busy
        ? '取消互传'
        : term == null
        ? '重新接收'
        : '发送课表';
    return IosGroupedPage(
      title: term == null ? '蓝牙接收' : '蓝牙发送',
      maxWidth: 560,
      body: ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 32),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          if (term != null && !sent)
            IosGroup(
              footer: editing ? '请对方在「课表与存档」点右上角的「蓝牙接收」。' : null,
              children: [
                IosRow(
                  icon: Icons.calendar_month_rounded,
                  tint: const Color(0xFF3478F6),
                  title: term.name,
                  subtitle:
                      '${term.courses.length} 门课 · ${term.exams.length} 场考试',
                ),
                if (editing)
                  IosFieldRow(
                    label: '接收码',
                    controller: input,
                    keyboardType: TextInputType.number,
                    hint: '8 位数字',
                    onChanged: (_) => setState(() => error = null),
                    error: digits.isNotEmpty && !ready ? '请填写 8 位数字' : null,
                  ),
              ],
            ),
          if (pin != null)
            IosGroup(
              footer: '请对方左滑课表，点「分享 → 蓝牙发送」并输入接收码。收到后先预览，确认才会新增课表。',
              children: [
                IosRow(
                  icon: Icons.bluetooth_rounded,
                  tint: const Color(0xFF3478F6),
                  title: '等待对方发送',
                  trailing: _Expiry(expires!),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '${pin.substring(0, 4)} ${pin.substring(4)}',
                        semanticsLabel: '接收码 ${pin.split('').join(' ')}',
                        style: TextStyle(
                          color: scheme.onSurface,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 3,
                          fontSize: 32,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else if (!editing || error != null) ...[
            if (term != null && !sent) const SizedBox(height: 20),
            IosGroup(
              children: [
                if (sent)
                  const IosInfoRow(
                    Icons.check_circle_rounded,
                    Color(0xFF34C759),
                    '对方已收到课表',
                    '请对方在预览页确认导入。',
                  )
                else if (error != null)
                  IosInfoRow(
                    Icons.info_outline_rounded,
                    const Color(0xFFFF9F0A),
                    '未完成互传',
                    error!,
                  )
                else
                  IosRow(
                    icon: Icons.bluetooth_connected_rounded,
                    tint: const Color(0xFF3478F6),
                    title: message ?? '正在准备蓝牙',
                    subtitle: '两台手机请保持咕嘎在前台',
                    value: progress == null
                        ? null
                        : '${(progress! * 100).floor()}%',
                  ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          IosGroup(
            footer: editing ? '课表加密发送。学校绑定、个人备注和考试座位号留在本机。' : null,
            children: [
              IosRow(
                key: const ValueKey('guga-nearby-action'),
                icon: busy
                    ? Icons.close_rounded
                    : sent
                    ? Icons.check_rounded
                    : term == null
                    ? Icons.refresh_rounded
                    : Icons.send_rounded,
                tint: busy ? const Color(0xFFFF453A) : const Color(0xFF3478F6),
                title: action,
                titleColor: busy ? scheme.error : scheme.primary,
                enabled: ready,
                chevron: false,
                onTap: busy || sent
                    ? () {
                        transfer?.cancel();
                        Navigator.pop(context);
                      }
                    : start,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Expiry extends StatefulWidget {
  const _Expiry(this.until);
  final DateTime until;
  @override
  State<_Expiry> createState() => _ExpiryState();
}

class _ExpiryState extends State<_Expiry> {
  Timer? timer;

  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = widget.until
        .difference(DateTime.now())
        .inSeconds
        .clamp(0, 180);
    return Text(
      '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
      textAlign: TextAlign.center,
      style: TextStyle(
        color: IosColors.of(context).secondary,
        fontSize: 13,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}
