import 'generative_ui/lang/reply_blocks.dart';
import 'reply_intent.dart';
import 'turn_shape.dart';

/// 本轮的写作要求。只影响表达与输出预留，不改变工具权限。
abstract final class ReportWriting {
  static const prompt = '''报告写法（仅本轮）
开篇直接给出核心判断。篇幅和结构由用户要求和任务范围决定。按内容组织小节，标题概括要点，编号可选。
本轮按用户要求和主要结论安排配图，优先于通用的按节配图规则。用户明确要求可视化、图解或图表时，把图解作为交付要求。凡有数据、结构、时间线、对比或流程支撑的主要结论，都要在对应位置用图呈现。每幅图用独立的 guga 围栏，展示关键数值、关系或变化，图后解读其意义，不用图重复正文。用户只要文字或明确不要图时不画图。未指定形式时按内容需要配图。
范围大的任务，首稿就要完整覆盖各组成部分。写前梳理任务涉及的对象、阶段和交付项，逐一展开，不能只写摘要或列标题。评估时从总体表现深入到分项，逐项诊断差异及成因，提出有针对性的对策。说明演变过程要按阶段展开关键节点、转折原因和后续影响。制定行动方案要写清阶段目标、具体安排、优先顺序、频次或时长，说明检查方式和偏离目标时如何调整。
每节先给结论，再用具体事实、数据或例子讲透依据、关键推导和适用条件。对比时用一致的标准逐项判断，覆盖全部对象，说明各自优劣、适用情形和选择理由。区分事实和推断，缺少依据要说明，示例数值先注明假设。
交付前核对用户点名的要求和文中预告是否都已兑现。结尾总结关键取舍或下一步。简单问题直接回答，不为篇幅添加无关内容。''';

  static final _intent = RegExp(
    r'报告|复盘|梳理|(?<![核校针])对比(?!度)|发展历程|发展阶段|学习规划|评估|'
    r'分析(?:一下|下)?\s*我(?:的|这|本|上|下|最近)|'
    r'(?:做|写|给|来)(?:一?[个份次篇])?(?:可视化|学期|年度|学习|详细)?总结|'
    r'比较(?!喜欢|擅长|倾向|适合|推荐).{0,60}(?:差异|优缺点|异同|优劣|利弊|方案)|'
    r'\b(?:report|retrospective|comparison|timeline)\b',
    caseSensitive: false,
  );
  // 在既有简答、输出形式限制之外，尊重篇幅要求和对报告本身的否定。
  static final _limit = RegExp(
    r'(?:不[要用必需想许]?|无需|别|拒绝|禁止)(?:要|做|写|给我|生成|来|讲|说|回答|回复|任何|看|画|出|配|插|加|带|太|很|过|那么|这么|\s)*(?:长|图|报告|复盘|展开|详细|多字|那么多|这么多|太多)|'
    r'简单(?:地)?(?:对比|比较|分析|评估|总结|梳理|复盘)|简明|简略|短答|精简|短一?点|只[给说看需].{0,4}(?:结果|要点|结论)|'
    r'(?:只|仅)(?:需要|想要)(?:纯)?(?:文本|文字)|(?:不超过|限|控制在)\s*[一二三四五六七八九十百\d]+\s*[字句行]|[一二三四五六七八九十百\d]+\s*[字句]以?内|'
    r'\b(?:brief|concise|short|no long answer|(?:no|without) (?:any )?(?:images?|graphs?|figures?)|plain text)\b',
    caseSensitive: false,
  );
  // 查单个值、问词义和处理已有报告，不按多节写作处理。
  static final _other = RegExp(
    r'^(?:(?:请)?记住[，,:：]?\s*)?我(?:更|平时|一般|比较|通常|一直)?(?:喜欢|偏好|习惯|常用)[^，。；\n]+[。！!]?$|'
    r'发展阶段(?:分为|有|包括)(?:哪些|哪几[个种步]|几[个种步])(?:阶段)?[呢吗]?[？?。]?$|'
    r'(?:谢谢|感谢|多谢).{0,8}(?:报告|复盘|总结|评估)|'
    r'(?:翻译|润色|校对|修改|发送|提交|下载|打开).{0,10}报告|报告(?:天气|位置|日期)|生成报告的程序|'
    r'^(?:请问|请解释一下)?(?:什么是|何为)|(?:什么意思|是什么|怎么[读写拼]|怎么拼音|什么时候|几点|哪天|在哪[里儿]?|几[个页]字?|多少(?:分|页|字|天|个)?|对不对)[^，。；\n]{0,8}[？?。]?$|'
    r'(?:哪个|哪一个|谁|哪[边方项个种]|哪个数)(?:比较|更|最)?[大小高低多少快慢长短早晚]|'
    r'(?:对比|比较)(?:一下|下)?\s*(?:[a-z]|[\d.+-]+)\s*(?:和|与|及|、|,|，)\s*(?:[a-z]|[\d.+-]+)(?:的?大小)?[？?。]?$|'
    r'^(?:what (?:is|are)|who|when|where)\b',
    caseSensitive: false,
  );

  static bool requested(String input) {
    final text = input.trim();
    return _intent.hasMatch(text) &&
        !TurnShape.concise(text) &&
        !ReplyIntent.declined(text) &&
        !_limit.hasMatch(text) &&
        !_other.hasMatch(text);
  }

  // 只接受有明确结构的标题。普通有序列表和无句号的短行可以自然收尾。
  static final _emptyHeading = RegExp(
    r'^(?:#{1,6}(?:\s|$)|第[一二三四五六七八九十\d]+(?:节|章|部分)(?=[\s、：:]|$)|'
    r'[一二三四五六七八九十]+、(?:总结|结论|下一步|建议|行动计划)$)',
  );
  static final _unfinished = RegExp(
    r'(?:[,，、（(「“]|(?:因为|所以|但是|因此|例如|包括|分别为|取决于|从而|以便|接下来)|'
    r'\b(?:because|such as|in order to|which means))$',
    caseSensitive: false,
  );
  static final _promise = RegExp(
    r'(?:^|(?<=[。！？\n]))[ \t]*(?:接下来|下文|下面|下一?[节章]|后文)'
    r'(?:我们?会|将会?|会|再)?(?:给出|列出|提供|附上|说明|分析|讨论|介绍|展开|对比)'
    r'([^。！？：:，,\n]*)[。！]?(?=$|\n|(?<=[。！]))',
  );

  // 匹配明确要求的产物或引号点名的栏目，避免把背景资料中的名词当作指令。
  static final _request = RegExp(
    r'(?:单独列出|单列)\s*[:：]?\s*([\u4e00-\u9fff\w]{1,16})$|'
    r'(?:[+＋]|给出|给我|附(?!件|近|录)上?|包含|包括|提供|加上|列出|列明|需要|制作|生成|做出|'
    r'(?<=对比|比较|清单|排期|表|报告|时间线)[和与及、]|'
    r'\b(?:include|provide|with|add)\s+)\s*[:：]?\s*(?:一[份张个]|an?\s+)?'
    r'(?:[「“《"]([\u4e00-\u9fff\w ]{1,32})[」”》"]|'
    r'([\u4e00-\u9fff]{0,12}?(?:时间表|日程表|进度表|清单|对照表|对比表|预算表|路线图|时间线|排期)|'
    r'timeline|schedule|checklist))(?=$|[\s，。；、！？,;.!?+＋和与及并])',
    caseSensitive: false,
  );
  static final _optional = RegExp(
    r'不要|不必|不需要|不用|无需|(?<![分区])别|可选|可以不|可省略|如有|如果|酌情|按需|视情况|'
    r'\b(?:no|not|without|optional|if)\b',
    caseSensitive: false,
  );
  static final _schedule = RegExp(
    r'时间表|日程表|进度表|排期|时间线|timeline|schedule',
    caseSensitive: false,
  );
  static final _timed = RegExp(
    r'时间安排|进度安排|日程|里程碑|周[一二三四五六日天]|第[一二三四五六七八九十\d]+[天周月年]|'
    r'\d+月\d+日|\d{4}-\d\d?-\d\d?|\d{1,2}:\d\d|[|｜]\s*(?:日期|时间|周期|时段)\s*[|｜]|'
    r'\b(?:week|day|month)\s+\d+',
    caseSensitive: false,
  );
  static final _list = RegExp(
    r'^\s*(?:[-*+] |\d+[.)] |[□☐✓])',
    multiLine: true,
  );

  static bool _delivered(String item, String body) {
    if (body.contains(item)) return true;
    if (_schedule.hasMatch(item)) {
      return _schedule.hasMatch(body) || _timed.hasMatch(body);
    }
    if (item.endsWith('清单') || item == 'checklist') {
      final topic = item == 'checklist'
          ? ''
          : item.substring(0, item.length - 2);
      return body.contains(topic) &&
          (_list.hasMatch(body) ||
              body.contains('<checkbox') ||
              body.contains('|'));
    }
    return item.endsWith('表') &&
        body.contains('|') &&
        body.contains(item.substring(0, item.length - 1));
  }

  static Iterable<String> _required(String question) sync* {
    for (final clause in question.split(RegExp(r'[，。；！？\n,;!?]'))) {
      if (_optional.hasMatch(clause)) continue;
      for (final match in _request.allMatches(clause)) {
        yield (match[1] ?? match[2] ?? match[3]!).trim();
      }
    }
  }

  /// 只用本轮可见交付内容。连续拼接时保留原始空白，避免拆开半个词或围栏源码。
  static ({String prompt, bool continuous, bool openFence})? supplement(
    String text, {
    String question = '',
    bool truncated = false,
    bool interrupted = false,
  }) {
    final prose = StringBuffer(), visual = StringBuffer();
    var cursor = 0, open = false;
    for (final block in replyBlocks(text)) {
      // 补丁由图解交付阶段决定合并或一次整图回退，不能先触发补写。
      if (block.language == 'guga-patch') return null;
      prose.write(text.substring(cursor, block.start));
      prose.write('\n\uFFFC\n');
      if (block.incomplete) {
        open = true;
      } else if (const {
        'guga',
        'guga-card',
        'guga_card',
      }.contains(block.language)) {
        visual.writeln(block.source);
      }
      cursor = block.end;
    }
    prose.write(text.substring(cursor));
    final body = prose.toString().trimRight();
    final tail = body.substring(body.lastIndexOf('\n') + 1).trim();
    final heading = _emptyHeading.hasMatch(tail);
    // 预告本身不能算作交付证据。屏蔽示例的占位符保留了块相对标题的位置。
    final promises = _promise.allMatches(body).toList();
    final announced = promises.lastOrNull?.end == body.length;
    final fragment =
        !heading &&
        !announced &&
        (_unfinished.hasMatch(tail) ||
            (truncated || interrupted) &&
                !RegExp(r'[。！？.!?…」”）)\]|｜\uFFFC]$').hasMatch(tail) &&
                !_list.hasMatch(tail));
    final evidence = '${body.replaceAll(_promise, '')}\n$visual'.toLowerCase();
    final missing = <String>{
      for (final item in [
        ..._required(question),
        for (final promise in promises) ..._required('包含${promise[1]}'),
      ])
        if (!_delivered(item.toLowerCase(), evidence)) item,
    };
    final reasons = [
      if (open)
        '从未闭合围栏的断点继续，写完并闭合原围栏，不要重开。'
      else if (heading || announced || tail.endsWith('：') || tail.endsWith(':'))
        '写完末尾标题或预告引出的内容，不重复标题。'
      else if (fragment || truncated)
        '从输出断点接续，先接完被截断的内容。',
      if (missing.isNotEmpty) '补上明确要求但尚未交付的「${missing.join("、")}」。',
    ];
    if (reasons.isEmpty) return null;
    return (
      continuous: open || fragment,
      openFence: open,
      prompt:
          '接着上文，只补以下缺口。${reasons.join()}'
          '只输出新增内容，不重复已写段落，不重新写开头，不提续写过程。'
          '只用已有资料，不调用工具、不输出操作或记忆协议。',
    );
  }
}
