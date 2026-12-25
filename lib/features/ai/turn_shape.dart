/// 仅 switchesTopic 表示明确换题。题名和指代推断不划分历史。
/// 题名不决定画什么图、是否调用工具，更不能作为写操作的授权。
abstract final class TurnShape {
  // 仅用于向改写结果传递已知来源，绝不据此开放工具或扩大历史范围。
  static final _transform = RegExp(
    r'改写|转述|概括|总结|整理成|翻译|扩写|精简|缩写|重写|换个说法|'
    r'\b(?:rewrite|rephrase|summari[sz]e|translate|paraphrase)\b',
    caseSensitive: false,
  );
  static bool transformsPrevious(String input) =>
      _transform.hasMatch(input) && _priorTurn.hasMatch(input);

  static final _reference = RegExp(
    r'^(?:那|再|还|继续|接着|还是|修改|更改|改[为成到]|换[成一下个]|按[照刚]|如果|假如|现在|也用|能再|详细点|具体点|为什么呢|怎么来的|用同)|'
    r'这(?:里|样|次|些|个|一|种|道|题|张|步|幅|条|段|组|行|列|项|时|边|轮|两个|份)|'
    r'那(?:个|里|张|种|些|步|一|道|段|样)|它|上述|上面|上文|上[一轮个次图表步]|前[一面文者]|后者|刚才|刚刚|之前|'
    r'第[零一二三四五六七八九十百\d]+(?:个|种|步|行|列|项|张|页|题)|沿用|同样|原来|刚说|'
    r'再(?:讲|解释|举|来|画|说|算|具体|详细)|^举(?:[一两几]?[个种]|一)?例|重画|换个|改成|改为|替换|接下来|'
    r'不[太大]?(?:懂|明白|清楚|理解)|没[太有]?(?:听懂|看懂|懂|明白|连线)|[看听]不懂|'
    r'(?:怎么|哪儿|怎样)来的|说得|说人话|通俗[一点些]|[多少]一点|详细[一点些]|具体[一点些]|'
    r'\b(?:this|that|it|these|those|above|previous|again|continue|same|instead|another|its|them|earlier|more detail|what if)\b|[呢吗]$',
    caseSensitive: false,
  );
  static final _prefix = RegExp(
    r'^(?:请|麻烦|帮我|给我|能不能|可以|能否|能|你|想了解|我想了解|我想学|先|详细|简要|只用文字|一句话|通俗地|从零开始|简单|系统地|重新|换个话题[，, ]*)*'
    r'(?:讲讲|讲解|介绍|解释|说明|教我|说说|分析|推导|证明|什么是|什么叫|如何理解|怎么理解|你知道|你了解|谈谈|聊聊|'
    r'(?:please\s+)?(?:explain|describe|teach me|tell me about|what (?:is|are)|how does|why does)\s+)'
    r'(?:一下|一下子|下|一遍|一个|有关|关于)?\s*',
    caseSensitive: false,
  );
  static final _otherGoal = RegExp(
    r'^(?:你好|您好|哈[啰喽]|谢谢|再见|好的|好吧|知道了|嗯|明白|没事|不需要|不用了|早上好|晚上好|收到|请问|可以|是的|'
    r'今天|明天|昨天|这周|下周|下[个次]|现在|最近|当前|周[一二三四五六日末]|'
    r'我|我们|你|帮|替我|给我|请|要|想|需要|查|联网|搜索|找|看|做|写|列|生成|创建|安排|规划|调整|添加|新增|删除|更新|重试|保存|记录|记住|忘掉|打开|导入|输出|只|仅|别|不要|画|来[一个]|'
    r'有什么|有没有|能否|能不能|哪个|什么|多少|怎么|如何|为什么|几点|'
    r'(?:ok|yes|no|thanks?|hello|hi|bye|good morning|my|our|i|we|you|please|show|draw|use|make|write|find|search|look|add|save|remember|forget|list|plan|change|give|generate|check)\b)|'
    r'课表|日程|空档|空闲|待办|考试时间|考试日期|考场|时间表|复习计划|任务清单|附件|记忆|我的|预览|规划器|天气|打卡|翻译|润色|'
    r'可以吗|怎么办|什么[呢啊]?$|几[点个]|多少[钱个]?|哪里|什么时间|(?:一下|一点|一些|一遍|就好|吧|嘛|啊|呀|哦|了)$',
    caseSensitive: false,
  );
  static final _nominal = RegExp(
    r'^[\p{L}][\p{L}\p{M}\p{N} .+#·&/’()（）\-]{1,71}$',
    unicode: true,
  );
  // 在 subject 去掉句末标点、_prefix 去掉引导语之前区分疑问句和题名。
  // 英文省略句可以只剩名词和问号。中文仍允许用「题名？」开启讲解。
  static final _questionOrContinuation = RegExp(
    r'^(?:那|所以|然后|[a-z][^\n]*[?？]|'
    r'(?:so|and|then|what|how|why|which|who|whom|whose|when|where|'
    r'am|is|are|was|were|do|does|did|have|has|had|can|could|will|would|'
    r'shall|should|may|might|must)\b)',
    caseSensitive: false,
  );

  static String subject(String input) =>
      input.trim().replaceFirst(RegExp(r'[?？。！!.]+$'), '').trim();

  static final _sentenceEnd = RegExp(r'[。！？!?；;\n]|\.(?=\s)');
  static final _priorTurn = RegExp(
    r'上[一轮个次图表步]|前[一面文者]|刚才|刚刚|先前|之前|上述|上文|沿用|原来|'
    r'最[终新后](?:的|版|定(?:下来|好)?的)|定稿|(?:调整?|修[改订]|更[改新]|改|整理|确认)(?:好|完|过|后|完成)的|'
    r'\b(?:updated|revised|modified|adjusted|finalized|latest|(?:the|our) final|final (?:version|draft|plan|schedule|itinerary|list|outline|copy))\b|'
    r'(?:刚|已经|刚刚|当前|现在).{0,8}(?:调到|调过|拖到|选中|滑块|参数|读数|步骤)|'
    r'\b(?:above|previous|earlier|last time|as before|same as|again|continue|'
    r'current(?:ly)? (?:slider|selection|step|setting|value|parameter)|I (?:just )?(?:selected|set|changed))\b',
    caseSensitive: false,
  );

  static bool refersBack(String input) {
    final text = subject(input);
    if (_priorTurn.hasMatch(text)) return true;
    // 只有疑问词而无主语的短问句，沿用刚才的解释。
    if (RegExp(
      r'^(?:为什么|怎么会|什么意思|凭什么|然后呢|why|how so|what for)$',
      caseSensitive: false,
    ).hasMatch(text)) {
      return true;
    }
    // 独立教学问题后的代词通常回指本轮第一句。先判定主题句，避免将上一题
    // 的数据和控件引入本轮。明确指定使用上一轮时仍优先承接。
    final cut = _sentenceEnd.firstMatch(text);
    if (cut != null) {
      final first = text.substring(0, cut.start).trim();
      final tail = text.substring(cut.end).trimLeft();
      if (first.length >= 4 &&
          !_reference.hasMatch(first) &&
          (_prefix.hasMatch(first) || title(first)) &&
          RegExp(
            r'^(?:(?:请|再|并|也|还|能否|可以|希望|我想|让我|给我|用|把|将)|(?:please|let|allow|make|show|use|give|add|include|with|can|could|I want|I would)\b)',
            caseSensitive: false,
          ).hasMatch(tail)) {
        return false;
      }
    }
    return _reference.hasMatch(text) ||
        RegExp(
          r'^(?:\d|[+\-−=]|[a-zA-Z]\s*[:=]|把.{1,20}改|用.{1,8}代替|只要|还是|更详细|举例|例子|细节|具体点|简单点|换一种|重新|明白了|不对|why$|more$)',
          caseSensitive: false,
        ).hasMatch(text);
  }

  static bool title(String input) =>
      !_questionOrContinuation.hasMatch(input.trimLeft()) &&
      _title(subject(input));

  static bool _title(String text) =>
      _nominal.hasMatch(text) &&
      !_otherGoal.hasMatch(text) &&
      !_prefix.hasMatch(text) &&
      !refersBack(text);

  static bool switchesTopic(String input) => _switch.hasMatch(input.trimLeft());

  static final _anchor = RegExp(r'[a-z0-9]+(?:[._-][a-z0-9]+)*');
  static final _generic = RegExp(
    r'^(?:about|after|before|could|describe|details?|explain|from|give|have|into|list|make|more|plan|please|show|some|tell|that|them|these|this|what|when|where|which|will|with|would|your)$',
  );
  static final _outputRequest = RegExp(
    r'(?:完整|全部|逐[条段项]|详细|重新)?(?:列出|写出|整理|发给我|输出|展示|打印)(?:来|一下)?$',
  );

  /// 仅在已判成独立题名后检查。去掉讲解引导语和后续句，避免同一句式串题。
  static bool repeatsSubject(String input, Iterable<String> recent) {
    final topic = subject(input).replaceFirst(_prefix, '');
    final name = topic
        .split(_sentenceEnd)
        .first
        .trim()
        .replaceFirst(_outputRequest, '')
        .toLowerCase();
    if (!_nominal.hasMatch(name) && !RegExp(r'^\d{3,72}$').hasMatch(name)) {
      return false;
    }
    // 四个连续汉字能覆盖常见复合名词，避开「计划」「原理」等短通用词。
    // 英文按完整词匹配（至少四字母），含数字的编号至少三位，排除常见时刻、序号。
    final fragments = <String>{
      for (final m in RegExp(r'(?=([\u4e00-\u9fff]{4}))').allMatches(name))
        m[1]!,
    };
    final anchors = <String>{
      for (final m in _anchor.allMatches(name))
        if (m[0]!.length >= (m[0]!.contains(RegExp(r'\d')) ? 3 : 4) &&
            !_generic.hasMatch(m[0]!))
          m[0]!,
    };
    if (fragments.isEmpty && anchors.isEmpty) return false;
    for (final prior in recent) {
      if (fragments.any(prior.contains) ||
          anchors.isNotEmpty &&
              _anchor
                  .allMatches(prior.toLowerCase())
                  .any((m) => anchors.contains(m[0]))) {
        return true;
      }
    }
    return false;
  }

  static bool startsTopic(String input) {
    final text = subject(input);
    if (switchesTopic(input)) return true;
    if (text.isEmpty ||
        _questionOrContinuation.hasMatch(input.trimLeft()) ||
        refersBack(text)) {
      return false;
    }
    // 光靠字母/汉字和长度不能把含疑问成分的句子判成独立题名。
    if (FigureEdit.requested(text) ||
        RegExp(
          r'多少|多[久远长高宽大快]|几(?:[个次种倍度步层]|$)|为何|怎么|如何|是否|谁|哪[里个些种]|[么吗呢]$',
        ).hasMatch(text)) {
      return false;
    }
    if (_title(text)) return true;
    final topic = text.replaceFirst(_prefix, '').trim();
    if (topic == text) return false;
    return topic.runes.length >= 2 &&
        !RegExp(r'^(?:一下|例子|图解|一遍|细节|具体|原因|过程|详细|步骤|代码|为什么)$').hasMatch(topic);
  }

  static final _switch = RegExp(
    r'^(?:请|我们)?(?:换(?:个|一个)?(?:新)?(?:话题|主题)|另(?:起|开)(?:一个)?话题|新话题|切换话题)|^(?:new topic|change (?:the )?subject|switch topics)\b',
    caseSensitive: false,
  );

  /// 只允许无附加指令、无指代的单一名词短语作为相邻主题线索。
  static String? independentSubject(String input) {
    if (input.length > 100 || switchesTopic(input) || !startsTopic(input)) {
      return null;
    }
    final name = subject(input).replaceFirst(_prefix, '').trim();
    if (!title(name) ||
        !RegExp(r'^[\p{L}\p{M}· -]{2,48}$', unicode: true).hasMatch(name)) {
      return null;
    }
    return name;
  }

  static bool concise(String text) => RegExp(
    r'简短|简述|一句话|简单(?:定义|说|讲|点|解释)|简要|简洁|简答|概括|字以内|长话短说|只要结论|不要展开|briefly|in one sentence|short answer|tl;dr',
    caseSensitive: false,
  ).hasMatch(text);
}

/// 编辑措辞帮助识别承接和定位较早的图，不决定修改稿可删减哪些内容。
abstract final class FigureEdit {
  static const _remove =
      r'去掉|移除|删除|删掉|删去|替换|换成|删|\b(?:remove|delete|drop|replace)\b';
  static final _removal = RegExp(_remove, caseSensitive: false);
  static final _action = RegExp(
    '$_remove|'
    r'修改|更改|调整|重画|复用|沿用|重用|照搬|添加|增加|减少|扩展|继续画|'
    r'放大|缩小|加粗|加大|加宽|加深|减小|减半|再[加减]|设置[成到为]|'
    r'[改换调设加减缩](?:成|为|到|至|上|下|高|低|大|小|宽|窄|一|半|点|些|\s*\d)|'
    r'^(?:请|麻烦|帮我|再|只)*[改换调设加减](?!速度|速率|法|计|置|备|查|研|算)|'
    r'\b(?:edit|modify|change|make|set|redraw|reuse|extend|add|increase|decrease|reduce|enlarge|shrink|build on)\b',
    caseSensitive: false,
  );
  static final _uncertain = RegExp(
    r'[？?]|如何|怎么|为什么|什么|能否|是否|假如|如果|修改记录|怎样|[吗么呢]$|'
    r'\b(?:how|why|if|whether|explain|describe|what|when|did|history)\b',
    caseSensitive: false,
  );
  // 列举、解释等指令中的动作词可以是说明对象。只排除这个分句，
  // 后面独立提出的修改仍可定位；说明里的“删除”也不能放宽对照。
  static final _enumerate = RegExp(
    r'^(?:请|麻烦|帮我|给我|先|再|只|用文字|直接)*(?:列出|列一下|列举|列明|罗列|整理|汇总|总结|概括|归纳)|'
    r'^(?:please\s+)?(?:list|summari[sz]e|enumerate|outline)\b',
    caseSensitive: false,
  );
  static final _negative = RegExp(
    '不(?:要|准|许|必|用|需要|能|想|再|得|(?=\\s*(?:改|${_action.pattern})))|'
    r'(?<![分特区类识鉴个])别|禁止|忽略|勿|'
    r"\b(?:no|not|never|don['’]t|without)\b",
    caseSensitive: false,
  );
  static final _code = RegExp(r'`[^`]*`');
  static final _clauses = RegExp(r'[，,。；;！!？?\n]');
  static final _remainder = RegExp(
    r'其他|其它|其余|剩下|别的|\b(?:rest|others?|anything else|everything else)\b',
    caseSensitive: false,
  );
  static final _omit = RegExp(
    r'不要\s*(.+?)了\s*$|\bwithout\s+(.+)',
    caseSensitive: false,
  );
  static final _deniedAction = RegExp(
    r'^(?:再|继续|去|帮我|随便|随意)*(?:动|改|画|做|用|操作)|'
    r'\b(?:changing|editing|modifying|removing|deleting|replacing|adding|altering)\b',
    caseSensitive: false,
  );
  static const _ordinals = [
    'first',
    'second',
    'third',
    'fourth',
    'fifth',
    'sixth',
    'seventh',
    'eighth',
    'ninth',
    'tenth',
  ];
  static final number = RegExp(
    r'第\s*(\d+|[一二三四五六七八九十])\s*[张幅个]?\s*图|图(?:解)?\s*(\d+|[一二三四五六七八九十])|'
    r'\b(?:figure|fig\.?|diagram)\s*#?\s*(\d+)\b|\b('
    '${_ordinals.join('|')}'
    r')\s+(?:figure|diagram|plot)\b',
    caseSensitive: false,
  );
  static final adjacent = RegExp(
    r'(?:刚才|刚刚|上一?[条轮])(?:的|那张|那幅|这张|回复中的)?图|[这那](?:张|幅|个)图|上图|'
    r'(?:刚才|刚刚|上一轮)的[^，。！？\n]{0,8}(?:曲线|坐标轴|图例|标注|滑块)|'
    r'\b(?:this|that|previous|last) (?:figure|chart|diagram|plot)\b',
    caseSensitive: false,
  );
  static final quote = RegExp(r'^\s*>\s*([^\n]+)', multiLine: true);
  static final _literal = RegExp(r'[「《“"]([^」》”"\n]+)[」》”"]');

  static bool _intent(String command) {
    if (command.contains('`') || _uncertain.hasMatch(command)) {
      return false;
    }
    var action = false;
    for (final part in command.split(_clauses)) {
      final clause = part.trim();
      if (TurnShape._prefix.hasMatch(clause) || _enumerate.hasMatch(clause)) {
        continue;
      }
      final refusal = _negative.firstMatch(clause);
      if (refusal != null) {
        // “不要…了”或 without 后接的是要省去的内容时，本身就是肯定的删除指令。
        final omission = _omit.matchAsPrefix(clause, refusal.start);
        if (omission != null) {
          final object = (omission[1] ?? omission[2]!).trim();
          if (!_action.hasMatch(object) && !_deniedAction.hasMatch(object)) {
            action = true;
            continue;
          }
        }
        final denied = clause.substring(refusal.end).trimLeft();
        // 保留其余部分的限制不撤销另一项肯定动作。
        if (!_remainder.hasMatch(clause) &&
            !_removal.hasMatch(denied) &&
            (_action.hasMatch(denied) ||
                RegExp(r'^(?:再)?改').hasMatch(denied))) {
          return false;
        }
      }
      final positive = clause.substring(0, refusal?.start);
      if (_action.hasMatch(positive)) action = true;
    }
    return action;
  }

  static String _command(String input) => input
      .replaceAll(quote, '')
      .replaceAll(_literal, '')
      .replaceAll(_code, '')
      .trim();

  static final _otherTarget = RegExp(
    r'上次|之前|先前|另[一外]|前[一两几]?[幅张个次轮]|提醒|待办|记忆|闹钟|'
    r'\b(?:earlier|previous|another|reminders?|alarms?|tasks?)\b',
    caseSensitive: false,
  );
  static final _report = RegExp(
    r'^(?:我(?:们)?(?:已|刚|之前|现在|把|将)|(?:i|we)\s+(?!(?:want|need|would like)\b))',
    caseSensitive: false,
  );

  static bool _reference(String input) =>
      input.contains('图') ||
      _literal.hasMatch(input) ||
      quote.hasMatch(input) ||
      number.hasMatch(input) ||
      adjacent.hasMatch(input);

  // 有其他目标限定时，不据此将本轮推断为承接上题。
  static bool continues(String input) =>
      !_reference(input) &&
      !_otherTarget.hasMatch(input) &&
      !_report.hasMatch(input) &&
      !TurnShape._prefix.hasMatch(input) &&
      _intent(_command(input));

  static final _leadingEdit = RegExp(
    r'^(?:请)?(?:复用|沿用|重用|重画|修改|扩展|reuse\b|edit\b)',
    caseSensitive: false,
  );

  static bool requested(String input) {
    final command = _command(input);
    return (_reference(input) || _leadingEdit.hasMatch(command)) &&
        _intent(command);
  }

  static int ordinal(RegExpMatch match) {
    if (match[4] case final String word) {
      return _ordinals.indexOf(word.toLowerCase()) + 1;
    }
    final raw = match[1] ?? match[2] ?? match[3]!;
    return int.tryParse(raw) ?? '一二三四五六七八九十'.indexOf(raw) + 1;
  }
}
