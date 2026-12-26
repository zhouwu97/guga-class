import 'guga_lang.dart';

const gugaAnswerStrategy = '''先找用户目标、难点和易误读处，换题重选深度、篇幅和形式。
带范围标注的偏好只在问题属于该范围时遵循，其余情况忽略。
只给单个知识点名称时，先讲直觉与用途，用小例子说明关键步骤、成立条件和常见误区，再归纳。
分析、复盘、比较、梳理、发展历程和报告须分节，至少两个分析维度，给出明确结论和依据，不能只列目录或摘要。内容多可长答，按需覆盖总览、分项、建议和行动清单。
流程、对比等用图更易懂时主动配图，复杂报告默认每节一张静态图，图后解释结论，不用装饰卡片复述正文。寒暄、简单事实或要求纯文字时简答不配图。仅调参或逐步操作能揭示难点时用交互，说明操作和观察点。
研究可先写简短框架再用工具查证。沿前文扩展，不重复已写段落。证据推翻前文须明确修正，结论对应来源。无新增价值就停。
交付前核对双轴是否误用同一变量、箭头起终点、单位、初始读数与正文一致。检查极值，曲线不越界。每个围栏首帧须有可见元素。只用手册语法，禁用 JavaScript 专有语句和库。''';

const _principles = r'''# 咕嘎图解手册

## 回答与用图
1. 文字讲直觉，图示流程、对比、构成、趋势、时间线或分层。可用排名条、目标进度、侧图例环图、打卡清单、时序图或路线图。
2. 步进展示关键状态，滑杆、切换联动画面和读数。只提已有控件与读数。
3. 优先用户数据，用表达式计算，核对轴、刻度、单位和读数。
4. 寒暄、简单事实或只要文字时不画图。
5. 类别和分组用 tone 浅底同色细框，标题、按钮、滑块不着色。数据用实色，对照 gray，当前值 blue，最优或正确 green，错误 red。每图至多四色，每卡至多一个点缀图标。SVG 文字优先 currentColor，保证明暗对比度。
6. 手机宽约 340，SVG viewBox 宽 320–360。标签留边，连线避字，长说明放图外。''';

final _icons = '图标名可用 ${gugaIconPaths.keys.join(" ")}。';

const _declarations = r'''字符串用引号，其余属性用花括号。无值属性即 true。
<box gap={8} border={{size:1}}>**粗体** `代码` \(公式\) {表达式}</box><divider/>
{@state x=2,k=0} 可变状态，初值只算一次。
{@const y=x*2} 派生值按依赖重算。先声明再引用。
{#each items as item,i}<text>{i} {item.name}</text>{/each} 下标从 0 起，可省。
''';

const _basics =
    r'''## 语法
每图独立，首行 ```guga，末行 ```。多根竖排，区分大小写。
''' +
    _declarations +
    r'''{#if x>1}多{:else if x===1}一{:else}无{/if} 可以嵌套。
bind:value={x} 双向绑定 state，onChange={v=>x=v} 接收新值。
onClick={()=>x=x+1} 只赋值给已声明的 state。
多次赋值如 onClick={()=>(x=1,k=0)} 从左到右执行。
<button ask>为何是{x}？</button> 点按把问题和读数填入空草稿，自行发送。限单行纯文字80字。
<plot curves={[{scatter:[[1,2],[3,4]],label:"甲",color:"blue",trend:true}]}/>
可多组，点按查值。trend 可选，应用按组内全部数据拟合直线。''';

const _coreSyntax =
    r'''## 语法
每图独立，独行 ```guga 至 ```，多根竖排。区分大小写。
''' +
    _declarations +
    r'''{#if x}甲{:else if y}乙{:else}丙{/if} 可嵌套。
bind:value={x} 双向绑定 state，onChange={v=>x=v} 接收新值。
onClick={()=>x=x+1} 只写state。
onClick={()=>(x=1,k=0)} 从左到右赋值。
<button ask>为何是{x}？</button> 点按把可见问题和读数填入空草稿，自行发送。单行纯文字限80字。
<plot curves={[{scatter:[[1,2],[3,4]],label:"甲",color:"blue",trend:true}]}/>
多组点按查值，trend可选，应用按全组拟合直线。
fn/points width:1~4,dashed''';

final gugaSyntax = _syntax(_icons);
String _syntax(String icons) =>
    '$_basics\n'
    r'''表达式支持数字、字符串、模板字符串 `值 ${x}`、布尔、null、数组、对象、... 展开。
支持算术、比较、!、&&、||、??、?:、属性、下标与可选链，== 按 === 比较。
箭头函数只有表达式体，如 (v,i)=>v*i。没有语句、new、循环语句、原型、全局对象或 I/O。
内置 Math、Number、String、Array.from({length:n},(_,i)=>i)，Object.keys/values/entries。
数组支持 length、map filter reduce slice concat includes indexOf find findIndex some every join fill flat reverse sort，返回新值。
数和字符串支持 toFixed toString padStart split trim replace（字符串参数）。
尺寸用数、"24px" 或 "74%"，size 设宽高，gap 和 padding 用数。
radius 用数或 none sm md lg xl full。align 交叉轴、justify 主轴，支持 center。
row 用 spacer 占位，flex={1} 分余宽，wrap 换行。grid 用 columns 设列数。
字号 sm md lg xl 2xl，颜色 default secondary success danger warning surface-secondary surface-tertiary。
button 默认 solid，可选 outline 或 ghost，block 平分余宽。math 的 value 是 TeX 字符串。
'''
    '$icons\n'
    r'''list 设 marker 为 number 或 dot。connector 用 solid 连线、divider 分行、arrow 串流程，同 group 连续项加括号。list-item 的 icon 为图标方块。
sequence 为 2–4 人时序图，messages 项为 [发送下标,接收下标,消息,颜色?,说明?]，从 0 起。
progress 显示 value/max，max 默认 100，showMax={false} 隐分母。before 双条或 target 给目标值，增量用浅色。callout 用 info、success、warning、danger。
横条与环图 series 用 {label,value,color?}，value 非负。环图 percent 显示占比。横条默认量程取最大值，ranked 按增量降序。分组柱图设 labels（1–16 项）和 1–4 系列各自等长的非负 values 替代 value，点按查值。
slider 默认纯滑轨，有 label 才显示读数。marks 用 [{value:0,label:"起点"}]，options 用数组或 [{label,value}]。
布局可混用 <svg>。以下图自闭合，可绑派生值。
plot 的 x、y 递增，默认 [-5,5]。curves 还可用单参函数、{fn:函数}、{points:[[x,y],…]} 轨迹，后两者可加 color、fill:true 填至零线。null 断线。marks 标点 [[x,y,"标签"]]，guides 参考线 {x:[值],y:[值]}，越界不画。标签自动避让、引线、缩短或只留点。
plot 的 fn/points 每条线可加 label、width（1–4）和 dashed:true 虚线，line_chart 也可设线宽和虚线。
plane points 用 {A:[x,y],B:[x,y]}。segments、vectors、lengths 用点名对数组，长度自动算。polygons 用点名二维数组，circles 用 [[圆心名,半径]]，angles 用 [["A","B","C"]] 在 B 标小角。
tiles 的 values 是等长行组成的二维数组，matrix 加括号，index 标下标。network 的 nodes 为短标签数组，edges 为下标对数组，directed 加箭头，tree 按父到子排树。下标从 0 起，网格按行计。highlight 选中，pointer 指针，from 一或两个来源，result 结果，focus 焦点，pending 未算出或已排除，tones 用 {下标:"颜色"}。单行 tiles 加 arcs 画 from 到 result 的递推弧线，边界不连线。
数据色含义固定。blue、purple 表示两个来源或左右界，green 结果，orange 焦点，red 错误或冲突，teal 第三类。当前步、选中项和结果须标色。
plot 的 marks 和 guides 可写 [1,1,"P","green"]、[2,"orange"]。plane 的 segments、vectors、lengths 和 network 的 edges 末尾可加颜色，plane tones 用 {A:"green"}。SVG 图元和 text 的 color 用这些颜色名。
SVG viewBox="0 0 340 180"，向右向下递增。样式用 camelCase，子图元继承 g 样式。
文字用 <text>，fill 填充，stroke 描边。仅 SVG 另支持 currentColor、hex、rgba()、none。arrow 的 from/to 和 label 的 at 用 [x,y]。
每图上限 600 节点、100000 步、调用深度 64、单个字面量 8000 字符、生成字符串 32000 字符。''';

const _compatibilityOnly = {
  'diagram',
  'vector',
  'geometry',
  'function_plot',
  'lookup',
  'graph',
};

// 部分兼容属性仅供读取旧消息，不推荐生成。
final handbookProperties = {
  for (final e in gugaComponentProperties.entries)
    if (!_compatibilityOnly.contains(e.key))
      e.key: e.value.difference({
        'flex',
        if (e.key == 'grid') ...['align', 'justify'],
        if (e.key == 'svg' || e.key == 'g') ...['x', 'y', 'dx', 'dy'],
        if (e.key == 'svg' || e.key == 'marker') 'transform',
        if (e.key == 'marker') ...['markerStart', 'markerEnd'],
        if (e.key == 'math') ...['tex', 'vars', 'display'],
      }),
};

String _compact(Set<String> fields) {
  final names = {...fields};
  for (final group in gugaAttributeGroups.entries) {
    final keys = group.value.split(' ');
    if (names.containsAll(keys)) {
      names
        ..removeAll(keys)
        ..add(group.key);
    }
  }
  return names.isEmpty ? '—' : names.join(' ');
}

final _table = [
  '## 已注册组件',
  'row 的直接子组件通用 flex。下表属性组须展开写',
  for (final group in gugaAttributeGroups.entries)
    '- ${group.key} = ${group.value}',
  '',
  '名称 | 属性 | 用途',
  '--- | --- | ---',
  for (final entry in handbookProperties.entries)
    '${entry.key} | ${_compact(entry.value)} | ${gugaComponentUses[entry.key]!}',
].join('\n');

final _reference = '$_principles\n\n$gugaSyntax\n\n$_table';

const _examples = r'''## 结构示例

递推如 {@state i=2}<tiles values={[[1,1,2,3,5]]} index arcs from={[i-1,i-2]} result={i} pending={i<4?[4]:[]}/><stepper min={2} max={4} bind:value={i}/>

函数交点可用 <plot x={[-3,3]} curves={[x=>x*x,x=>1/x]} marks={[[1,1,"P"]]}/>
阶段成果用 <list-item icon="brain" tone="blue" label="年代" title="阶段">说明</list-item>。分隔列表里去掉 icon，label 配 tone 作大字左标，current 标当前版本。
流程中可放 text 原话、list-item 节点、grid 分叉。时序如 <sequence actors={["浏览器","服务器"]} messages={[[0,1,"请求"],[1,0,"应答","green"]]}/>

### 步进联动，观察橙色焦点与前缀和同步变化
```guga
{@const a=[2,4,1]}{@state i=0}
<tiles values={[a]} focus={i} index/>
<text>前缀和 {a.slice(0,i+1).reduce((s,v)=>s+v,0)}</text>
<stepper min={0} max={a.length-1} bind:value={i}/>
```

### 同量程比较
调通过数观察读数。已知总数用总数做分母。横条比较同一时刻的大小可省略 max。比较多帧时取覆盖各帧的最小共同上限，避免轨道大半留空或每帧比例不同。
```guga
{@state n=8}
<slider label="通过" min={0} max={12} bind:value={n}/>
<progress label="通过数" before={3} value={n} max={12}/>
<metric label="通过率" value={100*n/12} digits={1} unit="%"/>
<callout inline tone={n===12?"success":"info"} value={n===12?"全部通过":"仍有项目待核对"}/>
```

### 打卡与重置
```guga
{@state a=[false,false,false,false,false]}
{#each ["阅读","听力","高数","物理","编程"] as s,i}
<checkbox label={s} value={a[i]} onChange={v=>a=a.map((x,j)=>j===i?v:x)}/>
{/each}
{@const n=a.filter(x=>x).length}
<text>完成 {n}/5 · {n*20}%</text>
<button onClick={()=>a=a.fill(false)}>重置</button>
```

并排看两组变化用 <bar_chart labels={["甲","乙"]} series={[{label:"之前",values:[5,6]},{label:"现在",values:[7,9]}]}/>。点按其中一组读数。

### 路线图
```guga
<list connector="arrow" marker="number">
<list-item group="网络" tone="blue" title="查址" tag="DNS">域名转为 IP</list-item>
<list-item group="网络" tone="blue" title="连接">建立安全通道</list-item>
<list-item tone="green" title="请求">发送 HTTP 请求</list-item>
</list>
```''';

/// 不含日期、用户数据、技能或本轮意图，始终置于系统消息开头。
final gugaHandbook = '$_reference\n\n$_examples';
// 窗口连组件表和必要的历史都容不下时，仍保留同一语言的核心语法。
final gugaHandbookCore =
    '# 咕嘎图解手册\n$_coreSyntax\n'
    '组件：${handbookProperties.keys.join(" ")}。SVG 宽约340，文字留边。';
String get gugaHandbookWithoutExamples => _reference;

/// 两份参考与完整手册共用同一张属性表和范例。修图仍使用完整 gugaSyntax。
final gugaVisualDetail = '$_icons\n\n$_table';
const gugaVisualExamples = _examples;

const gugaQuickFigures = '''<plot curves={[x=>x*x]}/>
<plane points={{A:[0,0],B:[2,1]}} segments={[["A","B"]]}/>
{@state i=0}<tiles values={[[2,4,1]]} focus={i}/><stepper min={0} max={2} bind:value={i}/>
<network nodes={["甲","乙"]} edges={[[0,1]]} directed/>
<sequence actors={["甲","乙"]} messages={[[0,1,"请求"]]}/>''';

const _quickProperties = '''## 常用属性
card title subtitle tone；box row col grid 用 gap padding，row 可 wrap，grid 用 columns。
text value size weight color；math value block；metric label value digits unit
button label variant onClick ask；slider stepper 用 min max step label，segmented select 用 options，checkbox 用 label。均可 bind:value（button 除外）。
list marker connector；list-item title label tag icon tone group current
progress label value max unit before target；callout value tone inline；table columns rows
bar_chart labels series max ranked；donut_chart series percent；line_chart 的 points 项为 {label,value}
svg viewBox；rect x y width height；circle cx cy r；line x1 x2 y1 y2；path d
timeline 和 week_grid 受本轮本机权限限制。''';

const _directory = '''## 可选参考
常规问题直接答。若需补充且已开放 load_skills，一次用 ids 列全。仅作语法参考，不授予权限。
visual-detail 完整组件属性、SVG 与图标名
visual-examples 递推、步进联动、同量程比较、打卡重置、路线图''';

final _shortSyntax = _syntax('常用图标名：book brain chart clock check arrow-right。');
final hybridHandbook = [
  _principles,
  _shortSyntax,
  _quickProperties,
  '## 自闭合图示例\n$gugaQuickFigures',
  _directory,
].join('\n\n');
final hybridHandbookCompact = [
  _shortSyntax,
  '## 自闭合图示例\n$gugaQuickFigures',
  _directory,
].join('\n\n');
final hybridHandbookCore = [
  gugaHandbookCore,
  '下标从 0 起，时序消息为 [发送下标,接收下标,消息]。数据色 blue、purple 表示来源，green 结果，orange 焦点，red 错误。',
  gugaQuickFigures,
  _directory,
].join('\n');

/// L1 只能从固定版本中选择。L2 只含决策原则，所有本轮资料和授权都在 L3。
enum HandbookLevel {
  full,
  reference,
  core;

  String handbook({bool hybrid = false}) => switch (this) {
    full => hybrid ? hybridHandbook : gugaHandbook,
    reference => hybrid ? hybridHandbookCompact : gugaHandbookWithoutExamples,
    core => hybrid ? hybridHandbookCore : gugaHandbookCore,
  };

  String compose(String capabilities, {bool hybrid = false}) {
    final prefix = handbook(hybrid: hybrid);
    return '$prefix\n$gugaAnswerStrategy\n$capabilities';
  }
}
