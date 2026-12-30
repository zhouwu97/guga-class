import 'guga_lang.dart';

const gugaAnswerStrategy =
    '''可用 Markdown。图能帮助理解时配图，只用手册语法。首帧画主图，交互参数联动图、标记和读数，解释可见控件的操作。固定坐标范围，核对端点、极值和单位。只补画法沿用上图对象、单位和控件，换题除外。作图有合理默认值就直接画并说明假设。
改图按“〔图 N 原件〕”，缺失才用 search_context。用一个 guga-patch 围栏写 ["唯一原文","新片段"] 组成的 JSON 数组，片段不可重叠，禁业务操作。表格和网页数据沿用应用保留的原名，勿写声明。课表数据须本轮重查。无原件或另画图给完整源码。''';

const _principles = r'''# 咕嘎图解手册

## 回答与用图
标题点明一个结论，主图配1–3个 metric，解释放正文。寒暄、简单事实、只要文字时不画图。
比较或趋势用 chart，函数用 plot，几何用 plane，数组或矩阵用 tiles，关系用 network，流程用 list，往来用 sequence，排名用 bar_chart ranked，装置示意才手画 svg。
步进展示关键帧，用用户数据和表达式计算。
card 不嵌套。并列用 grid/row，多张图文用 carousel，注释用 caption。手机宽340，标签留边，连线避字。
分组用 tone 浅底，标题、按钮、滑块不着色。每图至多四色（chart 自动配色），每卡至多一个图标。''';

final _icons = '图标名可用 ${gugaIconPaths.keys.join(" ")}。';

const _opening = r'''## 语法
每图独立，首行 ```guga，末行 ```。多根竖排，区分大小写。
字符串用引号，其余属性用花括号。无值属性即 true。''';

const _declarations = r'''
<box gap={8} border={{size:1}}>**粗体** `代码` \(公式\) {表达式}</box><divider/>
{@state x=2,k=0} 初值只算一次。
{@const y=x*2} 派生值联动。先声明后引用。
{#each items as item,i}<text>{i} {item.name}</text>{/each} 下标从0起。
''';

const _basics =
    '$_opening\n$_declarations'
    r'''{#if x>1}多{:else if x===1}一{:else}无{/if}
bind:value={x} 双向绑定 state，onChange={v=>x=v}
onClick={()=>x=x+1} 只改 state。
多次赋值 onClick={()=>(x=1,k=0)} 从左到右。
<button ask>为何是{x}？</button> 点按发送问题和所示读数，保留草稿。每条回复至多3个相关追问，无则省略。单行纯文字80字，联网禁用。
<plot curves={[{scatter:[[1,2],[3,4]],label:"甲",trend:true}]}/> trend 按组拟合直线。
新图引用本轮工具数据，如 data={get_statistics.课时}、{file_table}、{fetch_url.tables[0]}，第二次用工具名_2。图片只用工具给的 src={fetch_url.images[0].url}。''';

const _coreSyntax =
    '$_opening\n'
    r'''{@state x=2}{@const y=x*2}
{#each items as v,i}{v}{/each}{#if x}有{:else}无{/if}
bind:value={x} onChange={v=>x=v} onClick={()=>x=x+1} 只改 state。
<button ask>为何是{x}？</button> 点按发送含读数的问题，保留草稿。相关追问每条回复至多3个，无则省略。单行80字，联网禁用。
<plot curves={[{fn:t=>t*x,width:2,dashed:true}]} marks={[[0,0,"O"]]}/> scatter加trend:true拟合。
<chart type="line" data={[{月:"1月",量:3},{月:"2月",量:5}]} x="月" series={["量"]}/> 可选 bar area pie donut radar，最多5组。
新图引用本轮工具数据，如 data={get_statistics.课时}、{file_table}、{fetch_url.tables[0]}，第二次用工具名_2。图片限工具返回地址。''';

const _charts =
    r'''chart 用 data 行数组，x 填标签列名，series 填数值列名或 {key,label} 的数组，最多5组。也可用 data={{甲:3,乙:5}} 或 labels 配等长 series={[{label:"量",values:[3,5]}]}。
type 比较用 bar(≤60项)，趋势用 line 或 area(≤400点)，允许负数，null 断开。bar 和 area 可 stacked，正负值分别从零累积，y={[最小,最大]}。占比用 pie/donut(单组非负)，多维用 radar(3–8项非负无缺数)。
input 数字用 type="number"（空值 null）。date 限2000–2100年，天差 (Date.parse(b)-Date.parse(a))/86400000。''';

final gugaSyntax = _syntax(_icons);
String _syntax(String icons) =>
    '$_basics\n'
    r'''支持数、字符串、模板 `值 ${x}`、布尔、null、数组、对象、...展开。算术、比较、! && || ?? ?:、属性、下标、可选链，==同===。
箭头函数只写表达式如 (v,i)=>v*i。无语句、new、原型或I/O。
Math Number String Array.from({length:n},(_,i)=>i) Object.keys/values/entries
数组 length map filter reduce slice concat includes indexOf find findIndex some every join fill flat reverse sort，返回新值。
数和文本 toFixed toString padStart split trim replace(字符串)。
尺寸用数、"24px"或"74%"，size 设宽高，radius 可用 none sm md lg xl full。
align 交叉轴、justify 主轴，支持 center。row 用 flex={1} 分余宽，wrap 换行。
字号 sm md lg xl 2xl，颜色 default secondary success danger warning surface-secondary surface-tertiary。
button 可选 solid outline ghost，block 等宽。
'''
    '$_charts\n'
    '$icons\n'
    r'''list 的 marker 用 number/dot，connector 用 solid/divider/arrow，同 group 加括号。
sequence 限2–4人，messages 项为 [发送下标,接收下标,消息,颜色?,说明?]。
progress 显示 value/max，默认100，showMax={false} 隐分母，before 双条或 target 目标。callout 用 info success warning danger。
bar_chart 的 series 项为 {label,value,color?}，值非负。跨帧比较固定量程。
slider 加 label 显示读数，marks 如 [{value:0,label:"起点"}]。options 用数组或 [{label,value}]。
plot 的 x,y 递增，默认 [-5,5]。curves 支持单参函数、{fn:x=>表达式}、{points:[[x,y],…]}，null 断线。对象可加 color,label,width(1–4),dashed:true,fill:true(填至零线)。marks 如 [[1,1,"P","green"]]，guides 如 {x:[0],y:[[2,"orange"]]}。横向距离或周期用 span={[a,b,"区间名"]} 自动画双向箭头，端点跟随状态且均在 x 范围内。
plane points 如 {A:[0,0],B:[1,1]}。segments,vectors,lengths 用点名对数组，可追加颜色。polygons 用点名二维数组，circles 用 [[圆心名,半径]]，angles 用 [["A","B","C"]] 标B角。tones 如 {A:"green"}。
tiles values 等长二维数组，matrix 括号，index 下标，单行 arcs 连来源与结果。network nodes 标签数组，edges 下标对数组(可附颜色)，directed 箭头，tree 树。下标从0按行计。result绿、focus橙(无焦点为null)、pointer橙各用单个整数下标。多格高亮用 highlight 蓝。highlight、pending 淡出、from 来源(每步最多两项)用下标数组。分组用 tones 如 {0:"green",1:"blue"}。
数据色含义固定。blue purple 来源，green 结果，orange 焦点，red 错误，teal 第三类。当前步和结果须标色。
SVG viewBox="0 0 340 180"，右下为正，样式 camelCase，继承 g。fill 填充，stroke 描边，可用数据色、currentColor(文字优先)、hex、rgba()、none。arrow 的 from/to 和 label 的 at 用 [x,y]。
上限600节点、10万步、调用深度64、字面量8000字符、生成串32000字符。''';

const _compatibilityOnly = {
  'diagram',
  'vector',
  'geometry',
  'function_plot',
  'lookup',
  'graph',
  'line_chart',
  'donut_chart',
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
        if (e.key == 'bar_chart') 'labels',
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

// 固定成品只供开发预览与渲染测试，普通请求只需要语法和组件表。
const _showcase = r'''## 成品示例
```guga
{@const a=[{月份:"9月",甲:12,乙:16},{月份:"10月",甲:18,乙:19},{月份:"11月",甲:24,乙:21}]}
{@state k="bar"}
<title>11月甲店销量反超乙店</title>
<chart type={k} data={a} x="月份" series={["甲","乙"]} unit="件"/>
<segmented options={[{label:"柱状",value:"bar"},{label:"折线",value:"line"}]} bind:value={k}/>
<metric label="11月领先" value={a[2].甲-a[2].乙} unit="件"/>
<button ask>甲店每月增长多少？</button>
```
```guga
{@const a=[2,4,1]}{@state i=0}
<title>前缀和逐格累加</title>
<tiles values={[a]} focus={i} index/>
<metric label="当前前缀和" value={a.slice(0,i+1).reduce((s,v)=>s+v,0)}/>
<stepper min={0} max={a.length-1} bind:value={i}/>
```''';

final _reference = '$_principles\n\n$gugaSyntax\n\n$_table';

const _examples = r'''## 结构示例

递推如 {@state i=2}<tiles values={[[1,1,2,3,5]]} index arcs from={[i-1,i-2]} result={i} pending={i<4?[4]:[]}/><stepper min={2} max={4} bind:value={i}/>

### 同量程比较
```guga
{@state n=8}
<slider label="通过" min={0} max={12} bind:value={n}/>
<progress label="通过数" before={3} value={n} max={12}/>
<metric label="通过率" value={100*n/12} digits={1} unit="%"/>
<callout inline value={n===12?"全部通过":"仍需核对"}/>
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

### 路线图
```guga
<list connector="arrow">
<list-item title="查址" tag="DNS">域名转为 IP</list-item>
<list-item title="连接">建立安全通道</list-item>
<list-item title="请求">发送 HTTP 请求</list-item>
</list>
```''';

/// 完整手册另含三段结构示例，供开发预览和验证。
final gugaHandbook = '$_reference\n\n$_showcase\n\n$_examples';

/// 窗口连组件表和必要的历史都容不下时，仍保留同一语言的核心语法。
final gugaHandbookCore =
    '# 咕嘎图解手册\n$_coreSyntax\n'
    '组件：${handbookProperties.keys.join(" ")}。SVG 宽约340，文字留边。';

/// 系统提示的常规档。图解数据和解法由模型结合本轮内容提供。
String get gugaHandbookWithoutExamples => _reference;

/// L1 只能从固定版本中选择。L2 只含决策原则，所有本轮资料和授权都在 L3。
enum HandbookLevel {
  full,
  reference,
  core;

  String handbook() => switch (this) {
    full => gugaHandbook,
    reference => gugaHandbookWithoutExamples,
    core => gugaHandbookCore,
  };

  String compose(String capabilities) =>
      '${handbook()}\n$gugaAnswerStrategy\n$capabilities';
}
