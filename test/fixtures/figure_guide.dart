import 'dart:convert';

// 固定两版的差异原文，不从生产手册推导期望值。只还原第一条消息中
// 手册或修图语法的已知变化，其他字节仍和旧快照逐一核对。
const guideWireDelta = -129;
const guideTextDelta = -136;
const _oldSyntax = r'''## 语法
每图独立用 Markdown 围栏，首行 ```guga，末行 ```。只写组件语言，多根上下排列，围栏间变量独立。
<box gap={8}>内容</box> 或 <divider/>，区分大小写。
字符串用引号，其余属性用花括号，如 border={{size:1}}。
无值属性即 true。正文混排 **粗体**、`代码`、\(公式\) 和 {表达式}。
{@state x=2} 可变状态，初值只算一次。
{@const y=x*2} 派生值按依赖重算。先声明再引用。
{#each items as item,i}<text>{i} {item.name}</text>{/each} 下标从 0 开始，可省略下标。
{#if x>1}多{:else if x===1}一{:else}无{/if} 可以嵌套。
bind:value={x} 双向绑定 state，onChange={v=>x=v} 接收新值。
onClick={()=>x=x+1} 只赋值给已声明的 state。
多次赋值如 onClick={()=>(x=1,k=0)}，从左到右执行。
''';
const _changes = {
  '- markers = markerStart markerEnd\n': '',
  'text | value size weight textAlign tabularNums subtitle tag style transform x y dx dy markers paint svgText |':
      'text | value size weight textAlign tabularNums subtitle tag style transform markerStart markerEnd x y dx dy paint svgText |',
  'svg | viewBox width height markers paint svgText |':
      'svg | viewBox width height markerStart markerEnd paint svgText |',
  'g | transform markers paint svgText |':
      'g | transform markerStart markerEnd paint svgText |',
  'rect | x y width height rx ry transform markers paint |':
      'rect | x y width height rx ry transform markerStart markerEnd paint |',
  'circle | cx cy r transform markers paint |':
      'circle | cx cy r transform markerStart markerEnd paint |',
  'ellipse | cx cy rx ry transform markers paint |':
      'ellipse | cx cy rx ry transform markerStart markerEnd paint |',
  'line | x1 x2 y1 y2 transform markers paint |':
      'line | x1 x2 y1 y2 transform markerStart markerEnd paint |',
  'polyline | points transform markers paint |':
      'polyline | points transform markerStart markerEnd paint |',
  'polygon | points transform markers paint |':
      'polygon | points transform markerStart markerEnd paint |',
  'path | d transform markers paint |':
      'path | d transform markerStart markerEnd paint |',
  'arrow | from to x1 y1 x2 y2 label transform x y dx dy markers paint svgText |':
      'arrow | from to x1 y1 x2 y2 label transform markerStart markerEnd x y dx dy paint svgText |',
  'label | value text at x y dx dy transform markers paint svgText |':
      'label | value text at x y dx dy transform markerStart markerEnd paint svgText |',
  'plot 的 fn/points 每条线可加 label、width（1–4）和 dashed:true 虚线，line_chart 也可设线宽和虚线。\n':
      '',
  'points width dashed | 折线图': 'points | 折线图',
  '。SVG 宽约340，文字留边。': '。每图独立，SVG 画布宽约 340，给文字留边距。',
  r'''1. 文字讲直觉，图示流程、对比、构成、趋势、时间线或分层。可用排名条、目标进度、侧图例环图、打卡清单、时序图或路线图。
2. 步进展示关键状态，滑杆、切换联动画面和读数。只提已有控件与读数。
3. 优先用户数据，用表达式计算，核对轴、刻度、单位和读数。
4. 寒暄、简单事实或只要文字时不画图。
''': r'''1. 文字建立直觉，图解说明流程、对比、构成、趋势、时间线或分层。按需用排名条、目标进度、侧图例环形图、可勾选打卡清单、时序图或路线图。
2. 图服务于结论，不重复正文。交互用步进展示关键状态或用滑杆、切换联动画面与读数。
3. 正文只提已有控件与读数。
4. 用原始数据和表达式计算，勿手写结论。核对轴、刻度、单位和读数。
5. 优先用用户数据。
6. 寒暄、简单事实或要求纯文字时不画图。
''',
  r'''5. 类别''': r'''7. 类别''',
  r'''6. 手机''': r'''8. 手机''',
  r'''## 语法
每图独立，首行 ```guga，末行 ```。多根竖排，区分大小写。
字符串用引号，其余属性用花括号。无值属性即 true。
<box gap={8} border={{size:1}}>**粗体** `代码` \(公式\) {表达式}</box><divider/>
{@state x=2,k=0} 可变状态，初值只算一次。
{@const y=x*2} 派生值按依赖重算。先声明再引用。
{#each items as item,i}<text>{i} {item.name}</text>{/each} 下标从 0 起，可省。
{#if x>1}多{:else if x===1}一{:else}无{/if} 可以嵌套。
bind:value={x} 双向绑定 state，onChange={v=>x=v} 接收新值。
onClick={()=>x=x+1} 只赋值给已声明的 state。
多次赋值如 onClick={()=>(x=1,k=0)} 从左到右执行。
<button ask>为何是{x}？</button> 点按把问题和读数填入空草稿，自行发送。限单行纯文字80字。
<plot curves={[{scatter:[[1,2],[3,4]],label:"甲",color:"blue",trend:true}]}/>
可多组，点按查值。trend 可选，应用按组内全部数据拟合直线。
''':
      _oldSyntax,
  r'''## 语法
每图独立，独行 ```guga 至 ```，多根竖排。区分大小写。
字符串用引号，其余属性用花括号。无值属性即 true。
<box gap={8} border={{size:1}}>**粗体** `代码` \(公式\) {表达式}</box><divider/>
{@state x=2,k=0} 可变状态，初值只算一次。
{@const y=x*2} 派生值按依赖重算。先声明再引用。
{#each items as item,i}<text>{i} {item.name}</text>{/each} 下标从 0 起，可省。
{#if x}甲{:else if y}乙{:else}丙{/if} 可嵌套。
bind:value={x} 双向绑定 state，onChange={v=>x=v} 接收新值。
onClick={()=>x=x+1} 只写state。
onClick={()=>(x=1,k=0)} 从左到右赋值。
<button ask>为何是{x}？</button> 点按把可见问题和读数填入空草稿，自行发送。单行纯文字限80字。
<plot curves={[{scatter:[[1,2],[3,4]],label:"甲",color:"blue",trend:true}]}/>
多组点按查值，trend可选，应用按全组拟合直线。
fn/points width:1~4,dashed
''':
      _oldSyntax,
  r'''SVG viewBox="0 0 340 180"，向右向下递增。样式用 camelCase，子图元继承 g 样式。
文字用 <text>，fill 填充，stroke 描边。仅 SVG 另支持 currentColor、hex、rgba()、none。arrow 的 from/to 和 label 的 at 用 [x,y]。''':
      r'''SVG 的 viewBox 用 "0 0 340 180"，坐标向右向下增加，样式属性用 camelCase，g 的样式由子图元继承。
SVG 文字用 <text>，填充用 fill，描边用 stroke。数据用上述颜色名，仅 SVG 另支持 currentColor、hex、rgba() 和 none。arrow 的 from/to 与 label 的 at 用 [x,y]。''',
  r'''plane points 用 {A:[x,y],B:[x,y]}。segments、vectors、lengths 用点名对数组，长度自动算。polygons 用点名二维数组，circles 用 [[圆心名,半径]]，angles 用 [["A","B","C"]] 在 B 标小角。''':
      r'''plane 的 points 用 {A:[x,y],B:[x,y],…}。segments、vectors、lengths 是点名对数组，polygons 是点名数组的数组，circles 为 [[圆心名,半径]]，angles 为 [["A","B","C"]]，在 B 标小角。长度自动计算。''',
  r'''数据色含义固定。blue、purple 表示两个来源或左右界，green 结果，orange 焦点，red 错误或冲突，teal 第三类。当前步、选中项和结果须标色。
plot 的 marks 和 guides 可写 [1,1,"P","green"]、[2,"orange"]。plane 的 segments、vectors、lengths 和 network 的 edges 末尾可加颜色，plane tones 用 {A:"green"}。SVG 图元和 text 的 color 用这些颜色名。''':
      r'''数据色含义固定：blue、purple 为两个来源或左右边界，green 结果，orange 当前焦点，red 错误或冲突，teal 第三类。当前步、选中项和结果必须标色。plot 的 marks 项与 guides 值可加颜色，如 [1,1,"P","green"]、[2,"orange"]；plane 的 segments、vectors、lengths 及 network 的 edges 项末尾可加颜色，plane 的 tones 用 {A:"green"}。SVG 图元和 text 的 color 也用这些名字。''',
  r'''plot 的 x、y 递增，默认 [-5,5]。curves 还可用单参函数、{fn:函数}、{points:[[x,y],…]} 轨迹，后两者可加 color、fill:true 填至零线。null 断线。marks 标点 [[x,y,"标签"]]，guides 参考线 {x:[值],y:[值]}，越界不画。标签自动避让、引线、缩短或只留点。''':
      r'''plot 的 x、y 是递增范围，默认 [-5,5]。curves 数组每项用单参箭头函数、{fn:函数} 或 {points:[[x,y],…]} 轨迹，后两种可加 color 和 fill:true 填至零线。断点用 null。marks 用 [[x,y,"短标签"]]，guides 用 {x:[值],y:[值]}。范围外的标注点和参考线不画。标签自动避让，过密时用引线、缩短或只留点。''',
  r'''disabled onClick ask | 中性操作按钮''': r'''disabled onClick | 中性操作按钮''',
  r'''variant onClick ask；slider''': r'''variant onClick；slider''',
};

String beforeFigureGuide(String raw) {
  final rows = jsonDecode(raw)['messages'] as List;
  final first = rows.first as Map;
  final text = first['content'];
  if (text is! String ||
      !(first['role'] == 'system' &&
              (text.startsWith('# 咕嘎图解手册') || text.startsWith('## 语法')) ||
          rows.length == 1 &&
              first['role'] == 'user' &&
              text.contains('## 语法'))) {
    return raw;
  }
  var restored = text;
  for (final entry in _changes.entries) {
    restored = restored.replaceFirst(entry.key, entry.value);
  }
  return raw.replaceFirst(
    jsonEncode(first),
    jsonEncode({...first, 'content': restored}),
  );
}
