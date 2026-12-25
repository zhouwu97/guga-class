# 立绘小咕嘎

测试功能。打开开发者模式后，在 AI 设置的「陪伴形象」里选「立绘小咕嘎」。没打开开发者模式、设备不支持或加载失败时，AI 页显示像素小咕嘎。支持 64 位安卓和 iOS。

## 代码

| 文件 | 作用 |
| --- | --- |
| [p2l.dart](../lib/features/ai/live2d/p2l.dart) | 调用运行库，用 `Canvas.drawVertices` 绘制 |
| [motion.dart](../lib/features/ai/live2d/motion.dart) | 动作混合与头发、尾巴的弹簧 |
| [body.dart](../lib/features/ai/live2d/body.dart) | 身体骨架：胯、腰、胸、头和两条手臂；猫耳的转动，转头时发箍、耳朵、后发的跟随 |
| [actor.dart](../lib/features/ai/live2d/actor.dart) | 状态、触摸、打字和说话的反应 |
| [stage.dart](../lib/features/ai/live2d/stage.dart) | 加载、排帧、触摸命中 |
| [scene.dart](../lib/features/ai/live2d/scene.dart) | AI 页里的位置：她、身前的话、输入框、展开的抽屉、键盘弹起 |
| [talk.dart](../lib/features/ai/live2d/talk.dart) | 她身前的对话框和卡片 |
| [faces.dart](../lib/features/ai/live2d/faces.dart) | 七种表情的数值 |
| [pet_face.dart](../lib/features/ai/pet_face.dart) | 她说哪一句、放哪些卡片、常驻输入框 |

动作数据在 `assets/live2d/motions.json`。`test/fixtures/live_pet_motion.json` 是网页样片的参数抽样，改动作引擎后要重新导出，否则对照测试会失败。

## 对话时的布局

- 她从头到裙摆站在画面里，位置不随内容和键盘变。裙摆下沿藏在输入框后面，淡出要在输入框上沿之前完成，否则两侧会露出切口。
- 身前自下而上：四个标签占满整行的底栏、常驻输入框、内容和确认卡片、她说的话、用户刚说的话。用户的话在她开口后收起。
- 说完停 `9 秒 + 每字 60 毫秒` 收起，留「再看刚才那句」。没答完、等确认、开着读屏时不收。
- 上拉横杠、点她的话或点卡片，展开成完整对话，她缩到顶上露头。下拉、点横杠或系统返回收回。完整对话只在展开时挂载。
- 可用高度不足 600 时，对话里不显示她，按普通对话排版，底栏也换回原来的样子。
- 输入框里没有模型入口，换模型和思考强度在右上角「更多」里。

## 她怎么说话

[companion.dart](../lib/features/ai/companion.dart) 里有说话方式的提示词，只在立绘在场时发送。

- 回答的第一段是她说出口的话，后面的正文放进卡片。`Spoken` 只看段落结构来分，不看关键词。旧对话没有按这个写，就说开头几句，全文留在卡片里。
- 回答最前面的 `[表情:开心]` 由 `AgentReply` 取走，不显示、不入库、不进复制内容。流式时写到一半也不显示。
- 表情数值在 [faces.dart](../lib/features/ai/live2d/faces.dart)。嘴、眉、眼写最终值，盖过待机动作自带的笑；头、身体、耳朵写偏移。演触摸反应时表情让位。

## 运行库

[p2l-runtime](https://github.com/tsunehimatoi/p2l-runtime) 1.7.0，提交 `83aa4e7307308eb2de358c070de697b78fc3d553`，MIT 许可。版本固定，升级前先跑对照测试和真机。

用 NDK 28 编译，去掉符号后把产物放到 `android/app/src/main/jniLibs/arm64-v8a/`：

```bash
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDK/toolchains/llvm/prebuilt/<系统>/bin/aarch64-linux-android24-clang"
cargo build --locked --release --lib --target aarch64-linux-android
llvm-strip --strip-unneeded libp2l_runtime.so
```

iOS 用静态库，放在 `ios/P2lRuntime/lib/` 下，由本地 pod `p2l_runtime` 包成动态框架，只导出 `exports.txt` 里的函数。编译前设 `IPHONEOS_DEPLOYMENT_TARGET=13.0`，分别编三个目标：

```bash
cargo rustc --locked --release --lib --target aarch64-apple-ios --crate-type staticlib
cargo rustc --locked --release --lib --target aarch64-apple-ios-sim --crate-type staticlib
cargo rustc --locked --release --lib --target x86_64-apple-ios --crate-type staticlib
```

用 `llvm-strip -S` 去掉调试信息，两个模拟器目标用 `llvm-lipo -create` 合并。苹果的链接只能在 macOS 上做，发版工作流会核对框架里有没有 `p2l_rig_load`。iPhone 正式版能编译，Intel 和苹果芯片模拟器上首页、面对面对话、抽屉都能画出来。还没有在真 iPhone 上试过帧率、发热和耗电。

## 容易踩的坑

- 安卓的 Impeller 在 `drawVertices` 里用半精度传贴图坐标，大贴图会出现锯齿台阶，电脑上的测试看不到。贴图因此拆成边长不超过 1300 的小图，内容平移半幅，用平铺模式让坐标落在 -0.5～0.5。`tex.json` 记录每个部件在哪张图、平移多少。
- 手机待机会降频，触摸后又会升到 120 赫兹且系统仍报 60。固定间隔的定时器和 `Ticker` 都会掉帧或跑得过快，`stage.dart` 按实际间隔校正。
- 她一动，叠在上面的毛玻璃每帧都要重算，光栅线程的占用会从约 27% 涨到近 60%。所以她在场时，AI 页浮起的控件改用不透明底色（`AiGlassScope`）；页面其他部分静止时，底栏玻璃每 0.4 秒才重取一次背景（`LiquidGlassSceneSource.calm`）。
- 刘海在眼睛周围是单独一层，和外面那份要重叠一点，否则边界会漏出一行像素。
- 抽屉的横杠在拖动时不能换层级，否则手势识别器被销毁，收不到松手，抽屉会停在半路。`tester.drag` 一步到位测不出来，要用 `timedDrag`。
- 两只手画在 `tex2.webp`（左边那只，在上）和 `tex3.webp`（右边那只，在下）里。新画的手不能超出网格，超出的部分会被裁掉。
- 投影、前后明暗和衣服褶皱直接画在四张贴图上，转头时不会重新计算。改贴图要从没加光影的底图改，再重新叠一遍，不要在成品上重复叠。
- 安卓的 Impeller 画网格时会忽略颜色滤镜，套一层 `saveLayer` 也会被合并掉，电脑上的测试看不到。整片染色改用纯色矩形加 `BlendMode.srcIn`。脸红和黑脸的变色写在顶点颜色上，用 `BlendMode.modulate` 和贴图相乘。
- 帧率、发热和边缘清晰度只能在真机上验收。
- 模型绑定里的身体是把裙摆钉死、上身整片变形，呼吸和前倾会把衣服拉长压扁，袖子和肩膀错开。所以 `ParamBodyAngleX/Y/Z`、`ParamBodyLean`、`ParamBreath` 不传给运行库，由 `body.dart` 按骨架移动顶点：弯曲集中在腰带附近，手固定在裙子上，手臂按肩、肘、腕求解。重新绑定或改部件名后要核对里面的关节坐标和部件名。
- 模型绑定里的猫耳是拽着耳尖拉长的，叠上抖耳会拉到 1.46 倍，像精灵耳。所以 `ParamCatEarL/R`、`ParamEarFlickL/R` 也不传给运行库，由 `body.dart` 让整只耳朵绕耳根转。
- 绑定里转头到底时发箍移 46、猫耳移 11、后发几乎不动，耳根会露底。`body.dart` 的 `_Follow` 按头的弧度把它们拉到一起。重新绑定后要核对耳根、耳尖坐标和各层的跟随量。
- 耳根、发箍和发夹底下的补底原来发灰，已在成品贴图 `tex0.webp`、`tex3.webp` 上单独调过颜色。从底图重做光影时，这一步要放在最后再做一次。
- 镜头（`Motion.lean`）只跟胯走，不跟头。点耳朵的判定按 `Motion.tilt` 转回正着的位置再比。
- 模型绑定里的脖子只跟身体走，头一歪就会脱节。`p2l.dart` 绘制时让脖子上端跟住后脑勺、下端留在领口，再把脸的轮廓下移一点投成下巴影子。重新绑定后要核对 `_skull`、`_collar`、`_nape` 三个位置。
