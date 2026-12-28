import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guga_schedule/features/ai/answer.dart';
import 'package:guga_schedule/features/ai/generative_ui/lang/lang_view.dart';
import 'package:guga_schedule/features/workspaces/workspace.dart'
    show UiLanguage;

import 'lang_capture.dart';

// 用完整正文直接渲染七处图解，和聊天页共用 Answer。
const _report = '''# 这学期的成绩，下一步怎么提？

**四科全部进步，C++ 涨幅最大。** 下学期可以先把一部分自习时间留给大学物理，它是目前唯一低于 80 分的科目。

## 一、四科均分提高了 13.5 分

```guga
{@const before=[72,80,65,70]}
{@const now=[88,85,90,78]}
{@const mean=now.reduce((s,v)=>s+v,0)/now.length}
<card gap={14}>
  <grid columns={2} gap={14}>
    <metric label="本学期 GPA" value={3.6} digits={2} color="green"/>
    <metric label="四科平均分" value={mean} digits={2} color="green"/>
    <metric label="进步科目" value={now.filter((x,i)=>x>before[i]).length} unit="门"/>
    <metric label="最大进步 · C++" value={90-65} unit="分"/>
  </grid>
  <divider/>
  <progress label="GPA 变化" before={3.1} value={3.6} max={4} color="green"/>
  <caption>进度条以满分 4.0 为例。四科均分按等权估算。</caption>
</card>
```

四科均分从 71.75 升到 85.25，GPA 从 3.1 升到 3.6。缺少各科学分和学校的绩点换算表，暂时不能算出各科对 GPA 提升的贡献。

## 二、哪门课进步最明显？

C++ 从四科最低的 65 分升至最高的 90 分。高数也跨过了 80 分。

```guga
<bar_chart title="四科成绩变化" labels={["高数","英语","C++","物理"]} max={100} unit="分" series={[{label:"提升前",values:[72,80,65,70],color:"gray"},{label:"本学期",values:[88,85,90,78],color:"blue"}]}/>
```

英语涨了 5 分，现在排第三。物理涨了 8 分，离英语还差 7 分。

```guga
{@const scores=[["高数",72,88],["英语",80,85],["C++",65,90],["大学物理",70,78]]}
<bar_chart ranked title="按提分幅度排名" unit="分" series={scores.map(r=>({label:r[0],value:r[2]-r[1]}))}/>
```

| 科目 | 之前 | 现在 | 提升 |
|---|---:|---:|---:|
| 高数 | 72 | 88 | +16 |
| 英语 | 80 | 85 | +5 |
| C++ | 65 | 90 | +25 |
| 大学物理 | 70 | 78 | +8 |
| **均分** | **71.75** | **85.25** | **+13.5** |

四科一共多拿了 54 分，其中 41 分来自 C++ 和高数。值得回看这两科的作业，找出哪些练习过一周还能独立完成。

## 三、四门课分别怎么练？

先看一遍错题，分清哪些题没思路，哪些题有思路却丢了分。

```guga
<list connector="divider">
  <list-item icon="code" tone="green" title="C++　保持独立解题能力">已到 90 分。每周独立写一个小程序，补测空输入和边界值。</list-item>
  <list-item icon="trend-up" tone="blue" title="高数　练习选方法">离 90 分差 2 分。每周两次限时混合练习，先写选用公式的理由。</list-item>
  <list-item icon="book" tone="purple" title="英语　稳定阅读准确率">从 80 升到 85 分。每周精读两篇文章，给错选项标出原文证据。</list-item>
  <list-item icon="target" tone="orange" title="大学物理　找出反复失分点">目前 78 分。挑出最近十道错题，按受力分析、列式、计算分组。</list-item>
</list>
```

仅凭分数还不能断定物理卡在哪一步。先从出现次数最多的一组挑两题，一周后换同类题再测。

## 四、先把物理的目标定在 85 分

假设下学期仍有这四门课或可比的后续课程，可以把**四科均分 90 分**作为挑战目标。

```guga
<card gap={14}>
  {#each [["高数",88,92],["英语",85,90],["C++",90,93],["大学物理",78,85]] as r}
    <progress label={r[0]} value={r[1]} target={r[2]} color="green"/>
  {/each}
  <caption>深色为当前成绩，浅色为建议提升幅度。</caption>
</card>
```

这组示例目标需要四科合计再提高 19 分，其中物理要提高 7 分。若下学期课程改变，第一次小测后按实际科目重新分配目标。

## 五、每周怎么分配自习时间？

**以每周 20 小时为例**，物理先分到 7 小时，另外三科也保留固定练习时间。

```guga
{@const plan=[{label:"大学物理",value:7,color:"orange"},{label:"高数",value:5,color:"blue"},{label:"C++",value:4,color:"green"},{label:"英语",value:4,color:"purple"}]}
<card><donut_chart percent center={plan.reduce((n,r)=>n+r.value,0)} centerLabel="每周自习" unit="h" series={plan}/></card>
```

物理的 7 小时可以拆成两次各 2 小时的专项练习、2 小时订正和 1 小时自测。若每周只有 10 小时，可先把各项时长减半，保留自测。

## 六、每周用一张清单检查效果

做完一项就勾选一次，周日再看哪些错题已经能独立解出。

```guga
{@const tasks=["物理错题分类，完成两次专项练习","完成两次高数限时混合练习","独立写一个 C++ 程序并测试边界","精读两篇英语文章，订正错题","闭卷重测上周两道同类题","记录本周错因，调整下周计划"]}
{@state done=tasks.map(x=>false)}
{@const n=done.filter(x=>x).length}
<card gap={8}>
  <title tag={Math.round(100*n/tasks.length)+"%"} tone="green">每周学习任务</title>
  <progress label="完成" value={n} max={tasks.length} color="green"/>
  {#each tasks as s,i}
    <checkbox label={s} value={done[i]} onChange={v=>done=done.map((x,j)=>j===i?v:x)}/>
  {/each}
  <divider/>
  <button variant="outline" onClick={()=>done=done.fill(false)}>重置打卡</button>
</card>
```

重置前记下两道自测题的用时和错因。如果连续两周在同一步出错，带着这两道题去找老师核对思路。

## 七、这周先做一件事

**今晚先挑出十道物理错题。** 在每道题旁标出第一次出错的步骤，出现最多的那一类，就是下次自习的练习主题。''';

void main() {
  testWidgets('393 宽成绩报告按正文顺序显示七处图解', (t) async {
    await t.runAsync(loadFonts);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(393, 5200);
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(
      MaterialApp(
        theme: previewTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: RepaintBoundary(
              key: key,
              child: const Material(
                color: Colors.white,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(18, 22, 18, 26),
                  child: Answer(_report, uiLanguage: UiLanguage.v2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await settlePreview(t);
    expect(find.byType(GugaLangView), findsNWidgets(7));
    expect(t.takeException(), isNull);
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final file = File('build/v1-gallery-r4/grades-light.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
