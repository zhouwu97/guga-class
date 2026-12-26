/// 仅记录本机绘制和补丁核对的结果，不含模型、用户或异常文本。
enum FigureNotice {
  unchanged('图没有变化，下面保留的是原来的图。'),
  kept('新图没有画成功，下面保留的是原来的图。'),
  notApplied('新图没有画成功，下面保留的是原来的图。文中提到的改动没有生效。'),
  editFailed('这次没有改成，原图未改动。文中提到的改动没有生效。'),
  missing('未能唯一确定要修改的图，原图未改动。');

  const FigureNotice(this.text);
  final String text;

  static String unavailable(int count) => '有 $count 处图解无法显示。';

  static bool valid(String text) {
    if (values.any((v) => v.text == text)) return true;
    final digits = RegExp(
      r'^有 ([1-9][0-9]{0,5}) 处图解无法显示。',
    ).firstMatch(text)?[1];
    return digits != null && text == unavailable(int.parse(digits));
  }
}
