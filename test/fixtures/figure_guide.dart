import 'dart:convert';

// 固定两版的差异原文，不从生产手册推导期望值。只还原第一条消息中
// 手册或修图语法的已知变化，其他字节仍和旧快照逐一核对。
const guideWireDelta = -67;
const guideTextDelta = -70;
const _changes = {
  '。SVG 宽约340，文字留边。': '。每图独立，SVG 画布宽约 340，给文字留边距。',
  r'''1. 文字讲直觉，图示流程、对比、构成、趋势、时间线或分层。可用排名条、目标进度、侧图例环图、打卡清单、时序图或路线图。
2. 图不复述正文。步进展示关键状态，滑杆、切换联动画面与读数。只提已有控件、读数。
3. 优先用户数据，用表达式算原值，核对轴、刻度、单位和读数。
4. 寒暄、简单事实或纯文字要求不画图。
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
每图独立，独行 ```guga 至 ```，多根竖排。区分大小写，字符串加引号，无值属性即 true。
<box gap={8} border={{size:1}}>**粗体** `代码` \(公式\) {表达式}</box><divider/>
先声明，{@state x=2,k=0} 初值一次，{@const y=x*2} 按依赖重算。
{#each a as v,i}{v}{/each} i 从0起可省。{#if x}甲{:else if y}乙{:else}丙{/if} 可嵌套。
bind:value={x} 双向，onChange={v=>x=v}，onClick={()=>(x=1,k=0)} 依次只写 state。
独立小错仅提示，可点补全，主图、数据、必要控件须完整。获准改图只回 guga-patch 围栏 JSON [["唯一原文","新文"]]，逐字匹配，多对勿重叠。
<button ask>为何是{x}？</button> 聊天点按只填空草稿，自行发送，单行纯文字限80字。
<plot curves={[{scatter:[[1,2],[3,4]],label:"甲",color:"blue",trend:true}]}/> 多组点按查值，trend 可选，由应用拟合直线。
''': r'''## 语法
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
''',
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
