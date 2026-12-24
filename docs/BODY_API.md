# 伙伴动作接口

接入自己的助手时，可以先在「动作调用」面板里运行一次 `observe`。拿到物品或目标的 `handle` 后，填进下一条动作的 JSON 参数。工具名、必填字段和取值范围以当前版本的 Schema 为准。

- 查操作名与参数示例，见[可调用的身体能力](#可调用的身体能力)。
- 接入自己的模型，见[自选大模型接入](#自选大模型接入)。
- 排查动作中断或接管，见[结果与控制权](#结果与控制权)。
- 安装、配对、语音和诊断日志见[本机助手手册](https://github.com/Im-Chuyu/Journey-Together/blob/main/tools/companion_bridge/README.md)。

## 可调用的身体能力

助手下方有“动作调用”面板：选接口、填 JSON 参数即可测试，无需接入模型。目标和物品使用观察结果/库存快照中的 `handle`，不能填实体 GUID 或 Lua 表。

接口还支持动作发现和组合执行。`query_actions` 查询物品、目标或坐标当前可用的原生动作，`perform_action` 使用匹配的动作和模式执行。`query_sites` 用于选址，`query_batch` 最多合并 8 个独立查询，`execute_sequence` 在首个失败处停下并报告已完成的步骤。字段类型和上限见[助手的能力定义](https://github.com/Im-Chuyu/Journey-Together/blob/main/tools/companion_bridge/capabilities.py)。

| 接口 | 参数示例 | 结果与范围 |
| --- | --- | --- |
| `make` | `{"recipe":"researchlab2","include_storage":true,"allow_stow":true}` | 直接取料、加工并制作或建造。建筑默认选附近合法位置，传 position 后严格使用该点。两项开关默认关闭 |
| `collect_materials` | `{"kind":"cook","query":"meatballs","include_storage":true}` | 单独执行一次配方取料。kind 可用 craft 或 cook。默认只用随身物品和地面物资。返回实际步骤及 materials.missing，制作、消耗和交付由后续动作决定 |
| `query_recipe` | `{"query":"科学机器","kind":"craft","count":1}` | 实时材料代码/数量/缺额/科技；料理kind=cook时给出验证过的组合与来源 |
| `get_capabilities` | `{}` | 当前角色、物品动作、实际装备槽及已有角色脚本目录 |
| `character_skill` | `{"ability":"read_book","recipe":"book_rain"}` | 只接受role.actions，调用原专属脚本；调味food/spice用物品句柄 |
| `harvest` | `{"target":"e8","recipe":"meatballs","wait":true}` | 核对菜名，等待仍在烹饪的锅，收取后返回实际产品句柄 |
| `observe` | `{"scope":"structures","filter":"researchlab3","radius":32}` | 地面资源、建筑、容器、生物、玩家或库存；范围最大 32，每次最多 40 个目标，容器内容共最多 64 条 |
| `move_to` | `{"destination":"base"}`、`{"target":"e1"}` 或 `{"position":{"x":10,"z":20}}` | 同分片长途赶路。也支持 `speaker`、`shore` 和用船句柄上船，回报实际位置及船/陆地状态 |
| `pickup` | `{"target":"e2","count":2,"container":"e4"}` | 地面拾取或从有权访问的容器取出。共享箱用实体箱句柄，箱内省略数量只取一件。地面背包自动穿戴并回报被替换的旧包 |
| `move_items` | `{"mode":"collect","prefab":"log","count":20}` 或 `{"mode":"deliver","prefab":"log","count":20,"destination":"e7"}` | 按确切种类跨堆搬运 1 至 40 件普通可堆叠物。collect 从同平台地面取物，半径默认 32。deliver 从随身库存交给指定活人或可访问的容器。count 是实际件数，targets 是堆数，remaining 是缺额 |
| `pickup_many` | `{"filter":"livinglog","radius":20}` 或 `{"targets":["e2","e3"]}` | 单次扫描附近地面后连续拾取，每堆默认整堆；最多100目标，最后一次汇总数量、失败及跳过项，不逐件请求模型 |
| `drop` | `{"item":"e3","count":1}` | 使用原版库存接口放下实际数量 |
| `transfer` | `{"item":"e3","destination":"e4","count":2}` | 转入可访问容器或活着的在线玩家库存，返回实际移动数量 |
| `equip` | `{"item":"e5"}` | 装备随身物品；已自动装备的不重复 Equip |
| `unequip` | `{"slot":"hands"}` | 槽位取观察slot或能力目录，支持额外槽，尊重锁定装备规则 |
| `craft` | `{"recipe":"spear","count":1}` 或 `{"recipe":"treasurechest","mode":"prepare","station":"e5"}` | 按当前配方用随身材料，缺科技时靠近匹配站。建筑支持预制作和独立落地 |
| `work` | `{"target":"e6","action":"CHOP","amount":3}` | CHOP/MINE/DIG/HAMMER/PICK/HARVEST；自动装备已携带的合适工具；`amount` 是工作动作次数，不是假定掉落数量 |
| `work_many` | `{"action":"PICK","filter":"grass","radius":20}` | 与pickup_many相同的targets/filter/radius选择；每株采一次，砍/挖/敲/采矿完成当前资源后再换目标。HAMMER 仅接受明确的 targets，单个目标用 work。缺工具停止并回报。drops 按品种列出本批仍可捡的掉落句柄，最多追踪 100 条，超出用 drops_limited 标记。用 pickup_many 指定 targets，picked 返回按品种统计的实际件数 |
| `eat` | `{"item":"e7"}` | 吃一份随身食物，保留角色饮食、禁食及致死保护，返回真实三维变化 |
| `cook` | `{"recipe":"frogglebunwich","station":"e8"}` | 在指定空锅用随身食材制作并收取一份指定料理；缺材料、锅忙、科技/角色不适用等返回原因。两份可组合调用两次 |
| `use_item` | `{"item":"e9","target":"e10","action":"HEAL"}` | 可调用这些物品组件动作及 `query_actions` 查到的原生动作，例如 HEAL、SEW、READ。READ 需要原版 reader 能力 |
| `interact` | `{"target":"e13","action":"SITON"}` | 对观察结果 `interactions` 公布的 SITON/TURNON/TURNOFF/ACTIVATE 交互；坐下复用原版坐椅子行为，真正坐稳才完成。开关/激活走原版动作和组件条件，不支持任意模组自定义动作 |
| `emote` | `{"emote":"sit"}` | 播放一次原生表情，例如坐地、挥手、跳舞 |
| `dismount` | `{}` | 下牛并等骑乘状态解除 |
| `revive` | `{"item":"e9","target":"e12"}` | 对同分片鬼魂使用随身复活道具，回报复活开始或目标已经复活 |
| `engage` | `{"target":"e8"}` | 持续追踪并接近当前实体、重复攻击至其死亡/取消/中断；可直接攻击移动目标，无须先move_to；保留武器、生存和跟随距离规则，拒绝攻击时立即反馈 |
| `disengage` | `{}` | 取消接口任务并复用原“跟随脱战”逻辑 |
| `follow` | `{}` 或 `{"player":"e12"}` | 恢复跟随当前领队的原版模式，设置好即完成，不占用身体任务。之后可直接拾取/工作，无须取消跟随；旧 distance 参数兼容接收，实际距离按原版规则 |
| `say` | `{"text":"我到旁边了。","speak":false}` | 显示动态台词，外部助手可选本机播报，播报状态另外更新 |
| `cancel` | `{"action_id":"结果中的动作编号"}` | 请求取消；busy 动作完成当前安全动画边界后取消，不强停状态图 |
| `get_action_status` | `{"action_id":"动作编号"}` | 查询实际状态、结果或失败原因 |

`scope` 可取 `nearby/inventory/all/structures/creatures/players/containers/items/interactions/terrain/farm/boats/scene`；`filter` 匹配 prefab 或本地化名称。`interactions` 查找带座位/机器/激活组件的附近实体，包括没有普通建筑标签的模组实体，也包含于 nearby/all。`contents:true` 只返回可访问容器内容。未观察到不等于全世界不存在。地面拾取省略count拿整堆，容器取物默认一件，配方取料时显式指定份数；craft(count)原本已在游戏内做完整批后回报，中途缺料/科技失败会停止。批量扫描不自动吸收后来生成的掉落物；中断时保留实际进度，安全/忙碌边界不变。

实体的 `interactions` 列出当前接口认识的交互类型，`occupied`/`switched_on` 提供座位占用/开关状态，真正执行时仍检查目标、权限和组件条件。例如“去那边坐一下”可以由模型组合观察与 `interact(SITON)`，伙伴沿现有坐椅子行为靠近、坐下并休息，后续任务可接管。椅子占用、超出原坐椅子范围等会失败，不擅自换坐别的椅子。手持道具仍使用 `use_item` 的已支持动作；骑牛和其他模组自定义使用动作不因这个接口自动获得支持。

也可在游戏控制台直接调用，例如：

```lua
c_myfriend_body("observe", {scope="structures", filter="researchlab3", radius=32})
-- 然后使用返回的 handle，而不是照抄下面的 e1：
c_myfriend_body("move_to", {target="e1", gait="run", distance=3})
```

## 结果与控制权

状态为 `accepted/running/completed/failed/interrupted/cancelled`。接收请求不是完成，语音回复不能替代执行回执。每个动作有 `action_id`，每次提交有 `request_id`；同一会话重复请求返回既有结果，不重复消费物品。

会话最多一个执行中的具体动作和一个待交接动作；新任务替换旧待执行项，旧动作在安全动画边界结束。危险期间待执行任务不启动，普通动作等待超过120秒、烹饪/角色/批量动作超过300秒会失败而非事后突然执行；实际运行超时从启动时重新计算。原游戏命令和模型任务双向接替，纯聊天/观察不停止工作。空闲恢复原行为，跟随仍是背景模式。任务优先级不绕过照明、进食、避险等原安全判断。

世界、角色或运行助手玩家离开会使会话失效；换领队保留连接并重新检查当前任务发言者的工作权限，不再符合时安全中断；不恢复跨分片的旧控制会话。动作、目标句柄、HTTP 回调、观察缓存与对话均不写伙伴存档。换体的破坏性库存捕获前先关闭接口并退回尚未开煮的食材，正常库存只读捕获/世界保存不会主动断开。已经开始的原版烹饪不会因取消而凭空撤销。

## 世界操作

存档(save_game)、回档(rollback_game)、暂停/恢复(pause_game)、踢人(kick_player)、原生黑名单(ban_player)不再要求管理员或授权；旧set_world_permission接口及旧授权数据停用。这不会修改游戏原本的管理员列表。

每项操作必须经过两条真实玩家消息：首次提出要求时接口仅返回needs_reason和approval_id，伙伴询问原因并结束这一轮；同一玩家回答后，模型判断理由是否合理，合理才附原样reason、approved:true及assessment请求执行。不合理则拒绝或追问，不能自己编理由。服务端核对真实消息、发言者、操作/次数/对象和审批号，拒绝同一轮直接执行、伪造原因、过期/重放；审批5分钟有效且不保存到存档。两轮过程均由服务器确认身份，游戏公屏仍须带伙伴名字。

踢人/加入黑名单必须先从world_control.players取得精确userid，重名先澄清，不猜代码；目标须在线。踢人调用原版TheNet:Kick，黑名单调用TheNet:Ban，区别于临时离开房间；模型应对封禁理由作更严格判断。回档count为份数，默认1；暂停paused可为true/false。首次和审核执行时参数不能更换。

requested:true只表示已安排原版操作，通常1秒后执行，不代表存档落盘或回档已经完成。回档/暂停/踢人/封禁请求成功后结束本轮，不能自动重发。洞穴由主分片统一处理，跨分片转发保留真实发言者和原因；游戏无法替模型核实事实，是否合理由所接模型判断。

## 配方、连续任务与现有角色脚本

制作前用`query_recipe`查当前游戏数据：支持配方代码/本地化名称，返回成品代码、每次用量、总用量、已持有/缺少数量、科技和角色消耗。制作失败也附带这些数据；不再依靠模型背配方。料理查询用 `kind=cook`，在随身物品和 32 单位内同平台的地面物资中找有效四格组合。加 `include_storage=true` 可同时查找允许取用的容器材料。锅的实际操作范围仍是 20 单位，`within_cooking_range=false` 时需先靠近。配方搜索仍在进行时返回 `pending`。

`cook`包含等待和取成品；锅烹饪/待取时关闭容器是原版正常状态。`harvest`可单独取现成料理或恢复上次中断的取菜，结果含成品items句柄，再用transfer交给owner.handle。容器权限、平台和距离仍检查，未放宽普通箱子的关闭限制。

助手第一次发出实物操作后，会在同一轮的后续步骤间保留轻量计划控制，防止原AI把材料吃掉、收走或捡回旧包。它不停止世界，也不压制危险、急饿、救援等行为；完成/失败或新游戏指令会释放，跟随和坐下仍是原来的非占用模式。游戏端租期30秒由有效轮询续期；断线/旧revision不能一直持有。纯聊天及查询不建立该控制。

明确drop/unequip的背包解除自动找回标记；pickup允许原版自动装备不进普通物品栏的包，成功按实际归属确认，不重复Equip。装备观察返回equipped、slot，支持已注册额外装备栏。

`get_capabilities`返回当前角色的role目录，`character_skill`只桥接已有脚本；不是为所有原版角色开发新能力。role.actions是可主动调用ID，role.automatic仅说明自动/被动支持。

| 角色 | 已接主动操作 | 原有自动/被动支持 |
| --- | --- | --- |
| 温蒂 | 阿比狂暴/防御、召回、骨灰罐制作 | 自动召唤与战斗模式 |
| 旺达 | 专有表/武器制作；随身表用use_item(CAST_POCKETWATCH) | 年龄自疗、警钟补燃料、绝望石装备调度 |
| 薇克巴顿 | 原书架读书流程、书/书架制作 | 书架记忆、末本保留规则 |
| 薇格弗德 | 原闪电枪制作/充能流程 | 原战斗冲刺与武器循环 |
| 沃利 | 原便携设备/香料制作及放置、料理调味 | 通用原生料理能力 |
| 沃拓克斯 | 制作/捏双尾心 | 灵魂平衡、收集和附近玩家治疗 |
| 沃姆伍德 | 调用原随身药物自疗 | 原自动自疗 |
| WX-78 | 无新增手动技能 | 电路、充能、插槽保存恢复 |

持有双尾心的其他伙伴也可按已有共享脚本捏心，原主人链接不被改写。角色操作保留原消耗、技能/物品、书籍末本、装备、放置等判定；没有真正READ或只造了中间材料不会报告目标已完成。阿比模式/召回是即时控制，不抢身体动作。其余主动技能可被新指令、安全条件、换体/迁移打断；本轮用完关闭相应原指令，旧清理不能覆盖新指令。

## 自选大模型接入

复制 `tools/companion_bridge/provider.example.py` 到自己的配置目录，实现：

```python
class MyAdapter:
    label = "我选择的模型"

    def decide(self, context):
        # context["utterance"]：玩家当前识别文字
        # context["snapshot"]：服务器提供的伙伴位置、三维、库存等
        # context["tools"]：工具名、说明、JSON Schema
        # context["results"]：本轮之前工具的真实结果
        # context["history"]：少量历史对话
        # 在这里调用自己选择的模型并转换其返回值。
        return {"skill": "observe", "arguments": {"scope": "structures"}}

def create_adapter():
    return MyAdapter()
```

以上只演示接口形状；实际模型适配器必须根据 `results` 推进计划并最终返回文字或 `{}`，不要无条件重复观察。

启动时指定自己选择的本地文件：

```powershell
python -B -m tools.companion_bridge --adapter "D:\自己的配置\my_model.py"
```

`decide` 返回最多一个技能及可选 text；动作结束后把真实结果送回。snapshot.action/pending/manual_task 区分执行、等待与游戏任务；revision 标记游戏新指令，旧版本回复失效。助手按输入轮次撤销旧模型规划，支持新话语接替上一轮；适配器可实现 cancel_pending() 来及时结束网络等待，不能取消的供应商请求返回后也不会执行旧回复。input_kind 为 user/ambient，ambient 按本轮tools与上述主动闲聊限制执行。同一玩家任务可连续调用多批工具，直到模型收尾或游戏控制权改变等终止条件。助手保留最近 32 个详细回执，早期回执滚出时标记 `results_limited`，任务笔记继续传递。

适配器上下文中的 `turn_id` 标识同一条任务。首轮的 `turn_phase` 为 `input`，后续为 `continuation`。网页续接把玩家原话放在 `original_request`，供换对话恢复。API 续接把快照增量和任务笔记附在匹配 `tool_call_id` 的工具回执中。玩家再次主动发出相同文字时，会获得新的任务编号。

例如 OpenAI Chat Completions 可将 `context["tools"]` 的条目包装为 `{"type":"function","function":tool}`，再将模型的函数名/JSON 参数映射回 `skill/arguments`。Responses 或其他供应商按其官方工具协议转换。严格 Schema 的可选/null 规则需要在适配层处理；本机助手会剔除参数中值为 null 的可选字段。参考 [OpenAI Function calling](https://developers.openai.com/api/docs/guides/function-calling)。

适配器是用户明确指定的本地 Python 程序，不从网络响应下载或执行代码。模型只能选择技能和参数，不能返回 Lua/Python 让游戏执行。密钥、SDK、模型和费用由你选择并保存在助手侧，不内置密钥。网页登录不是 API 密钥；改用正式 API 可走此适配入口，费用和模型可用性需另行核实。

## 部署、协议和验证边界

助手只绑定 `127.0.0.1:18766`，六位码换取随机 token。游戏/本机客户端端点拒绝浏览器 Origin；独立 `/v1/model/poll`、`/v1/model/result` 端点允许带正确长随机码的扩展请求，普通网页 Origin 仍拒绝。客户端用 `BodyRelay/BodyRelayReply` 转发短 POST 到**发起者本机**；服务器校验玩家、会话、权限和请求编号，不接受任意 URL。HTTP 不等待游戏动作完成；连续失败关闭控制。跨游戏会话的旧模型回复丢弃。 游戏公屏输入与动作回执入队会合并唤醒发送，同一连接仅一条交换在途，发起间隔至少 0.5 秒；完全空闲时下一次交换改为 2 秒，活跃输入、任务、计划及语音等待保持 0.5 秒节奏。每次发送仍读取当前状态，确认、去重、权限和重试规则保留；助手窗口在长时间空闲后首次发送，游戏接收可能等待下一次空闲交换（约 2 秒）。本项仅有定向桩计数及回归验证，未做真实游戏 CPU/帧率测量。更新后服务器和客户端重新进入世界以加载 Lua。

服务器和客户端均需更新模组。一台 Windows 电脑运行助手和网页即可为房间处理模型对话；公屏发言身份与运行助手的玩家分开。仍是一个逻辑伙伴、一个控制会话，身体任务一次执行一个；没有多伙伴或动态 3D 语音分发。无需开放公网端口。客户端转发已有定向模拟回归，真实远程客户端仍待实测。

专服设置 `model_dedicated_transport="admin_client"` 后，通过管理员客户端中继（支持不同分片），使用服务端管理员标志和配对码校验。专服回环自动配对在此模式下暂停。管理员身份取消或玩家离开时，原连接失效，过期回执不会执行动作。公屏权限继续由真实发言者决定。配对步骤见[管理员网页助手](https://github.com/Im-Chuyu/Journey-Together/blob/main/tools/companion_bridge/README.md#云服使用管理员电脑的网页助手)。

## 原生右键与道具组合能力

耕地机等按地皮部署的道具会给出 `deploy_action="DEPLOY_TILEARRIVE"`，调用 `perform_action` 时将它填入 `action`，同时传 `mode="POINT"`、`item` 和 `position`。普通 `DEPLOY` 请求只有在原生动作列表确实提供地皮部署时才会自动适配。请求动作不可用时，准备阶段的失败回执会列出该组合实际可用的 `actions`。

先observe取得实体/道具句柄，再query_actions查询当前真实动作，最后perform_action执行同一组action/mode/目标。模式包含INVENTORY（身上物品/装备自身使用）、USEITEM（物品给予或使用于实体）、EQUIPPED（手部装备指向实体）、POINT（指向坐标）及SCENE（右键建筑）。right默认true，可设false查询原版左键动作。支持原版及已注册模组组件动作，不是任意Lua执行器；原动作的角色、冷却、消耗、目标及PVP条件继续有效。多选法术菜单等特殊UI仍取决于该道具是否提供可执行动作。

传送魔杖可查询并执行CASTSPELL，橙色法杖可执行POINT/BLINK；接口沿用原玩家自动装备和原生施法距离，不先走进目的地。唱片插留声机是USEITEM/GIVE，transfer到这种收礼建筑也会走原版给予，不能绕成直接塞库存。已有use_item和interact兼容查询到的新动作。

work的CHOP/MINE/DIG/HAMMER省略amount即完成单个目标后统一回报；只有明确要求敲几下才填amount，多目标仍用work_many。snapshot.blockers列出低饱食、黑暗、温度、受伤、威胁等具体让位原因，不把所有failed当成避险。非紧急树荫乘凉不拦截模型工作，真正危险仍优先。

语气与生命语义更新：伙伴改名后，模型优先按当前名字的称谓关系说话，例如温蒂改名为“妹妹”会采用更亲近自然的妹妹语气；技能/权限仍按实际实体。模组角色按名字和玩家明确设定回应。说明文字已改纯文本，无Markdown表格，接口/快照数据和回复仍保留JSON协议。
旺达内部health表示余寿，快照同时提供health_kind及age/age_max；正常衰老不属于受伤。已修复oldager_component事件被当作环境危害导致反复避险的问题，真实伤害继续处理。新的game_safety日志记录具体原因码并区分生命语义，便于判断模型说法是否有依据。需重进世界并重启助手加载。

通用批量查询与动作序列：query_batch(queries)一次返回至多8个独立observe/query_recipe/query_sites/query_actions/get_capabilities结果，减少分开询问工具、地面、箱子、材料和配方的模型往返。现有snapshot.inventory可直接使用；可填充物品公开fill_percent/fill_full，不把水量当损坏。重复查询只在本次批内复用，不跨请求缓存新掉落。
execute_sequence(steps)一次连续执行至多64个展开步骤，步骤包含id、skill、arguments。支持普通移动/物品/装备/制作/工作/烹饪/使用/原生动作及原有批量拾取/工作，也可插入五种只读查询。后续参数用$tool.items.1.handle这类字符串引用前步result；完成或首次失败统一回报steps/completed/failed_step/in_progress，不回滚已完成步骤。未知分支由模型重新判断，失败时可拆成单步，仅补做剩余；不支持嵌套序列、世界操作、跟随/战斗、角色代理及持续委派坐下，这些仍走原独立入口。序列600秒上限，权限与紧急中断不变，断线/新指令能安全停止。
锤建筑/铲植物已有work(HAMMER/DIG)，默认做到目标完成；种子用原生PLANT/PLANTSOIL，植物/地皮等部署用DEPLOY及实际变体，干草叉挖地皮用TERRAFORM。必须符合原版地形和间距条件。普通物品drop支持position，先到指定位置再放下；不把普通丢弃当成种植/铺地皮。
批量查询结果总预算约18KB，超量标limited/truncated，未返回不代表没有；序列每步对外结果有大小限制，内部保留实际结果供引用。


### 任务准备、选址和局部恢复

`query_recipe(kind="craft", count=N)` 一次查询总需求/身上缺额、32 单位内地面优先的取料 `sources(item/count/source/container)`、剩余 `unavailable`、适用的 `stations`，建筑另带 `placement.sites`。箱子仍受原权限和同平台限制；`supplies_limited` 或容器 `contents_limited` 表示未覆盖所有来源，不能据此断言材料不存在。默认省略 `craft.station`，科技已满足时直接制作，需要时自动靠近匹配站。只有需要指定某一站时才传 `station`。

`technology_status.permanently_unlocked` 表示原版 Builder 已记录该配方的解锁，`allows_permanent_unlock` 表示原型制作能否记录解锁。当前角色、工作站或临时科技也可能让 `known` 或 `satisfied` 为真，执行时以实时条件为准。`manufactured=true` 的配方每次都要求可用的匹配工作站。

新增 `query_sites(recipe或item, position?, radius?)`，既可直接查询，也可放入 `query_batch`/`execute_sequence`。搜索中心距伙伴不超过32，半径1～16（默认12）；最多采样64点，返回最多8个有间距的候选及周围建筑。建筑使用原版 `Map:CanDeployRecipeAtPoint`；携带的可部署物使用原版 `deployable:CanDeploy`，整地块部署物先对齐地块中心。不会生成测试实体、预占位置或修改地图。`no_valid_site_in_sample` 只表示本次采样未找到。候选不是布局建议或可达保证，模型须按玩家指定区域和用途选择，无法判断时先问玩家。

建筑 `craft` 在落地时需要 `position`，每步 `count=1`；多座建筑在一个 `execute_sequence` 中分别给不同坐标。便携物品仍支持 `craft(count)`。建筑在安排动作及实际执行校验时检查位置；`placement_required` / `distinct_placement_steps_required` / `placement_blocked` 区分缺少选址、批量同址及地点被占。已完成步骤不回滚；模型只补做失败及未执行部分，不重新取料或重复建筑。首次位置检查失败明确返回 `materials_consumed=false`；其他失败以真实库存及回执为准。

陆地落点有人站着时，伙伴尝试通过自己的短程步行动作清场，随后复查原坐标。指定落点的 `query_sites` 与 `placement_blocked` 详情用 `player_occupies_site` 单独报告当前玩家占用。若仍被占用，可请玩家让开后重试原点。已准备的建筑保留，可用 `craft(mode="place")` 继续落地。

提示词按扮演身份、游戏基础、接口协作、权限与行为细则、输出格式组织；强调批量依赖规划、制作地点与用途地点分开、无合适地点先询问。模型请求快照按名字、实体角色、饱食/理智/生命/温度/潮湿、世界、环境、库存、执行权限信息的顺序输出；保留权限和回执所需字段。世界增加日内 `time`，环境增加地面 `items` 与带 `boss=true` 的 `bosses`，沿用原有低频环境刷新及时间戳，非每帧扫描。

网页扩展补充新建对话文字变体与快捷键标签，找不到可见入口时在同一站点公开首页续接；仍校验 pending nonce、自动新对话开关及两次换页上限。豆包兼容无 textbox/lexical 标记的富文本编辑器及编辑器外层发送控件，输入使用带 inputType 的事件；输入未清空且无上限提示时返回 `send_not_confirmed`，不把点击成功当发送成功，也不重复点击。更新后重启助手、重新加载扩展并刷新模型标签页。

容器取放的表现：`pickup` 从箱子/冰箱/盐盒等容器取物、`transfer` 向容器存物时，接口内部自动接近、打开、取放并关闭；开门和取放是两次原生短动作，模型仍只发一次接口请求，序列也可照常使用。不会远距离开门；取放前重验容器可用性、打开状态和来源是否变化。任务结束、失败、取消或断线均清理本次自行打开的容器；领队或伙伴原先已打开的容器保持其原有开关所有权。普通观察/配方查询仍只读，不为了查询物资打开全部箱子；烹饪和 trader 给予保留专用原生流程。`container_unavailable` / `container_cannot_open` / `container_not_open` / `item_moved` 可用于定位卡住的条件。真实动画和远端客户端尚未实测。


### 地形观察与布局

`observe(scope="terrain",radius=8)` 返回附近地块id/name、center、bounds、size、farming_soil、tillable及可用的moist状态。半径最多16、最多49地块，结果仍含时间和limited。普通nearby/all/interactions显式观察现在覆盖土坑、作物照料实体、水源及热源等先前未收录的对象。实体描述补burnable/building/burning、燃料类型及current/maximum/percent、容器slots/used/free/accepts_stacks、soil/tendable/growth_stage/soil_moist；缺字段表示未知，空观察/截断不等于安全证明。这些补充不引入周期农田或物资扫描。

`query_actions(item,position)` 省略mode时同时检查坐标动作和坐标0.6单位内最近可交互实体的物品/手部动作。显式SCENE/USEITEM/EQUIPPED也可用position定位附近目标；返回真实target/item/position和动作，歧义应由模型通过观察确定。实体动作仍在执行前重新验证。例如锄地可返回新entities，后续可引用土坑句柄；也可查询种子和该坐标取得PLANTSOIL的target。原生动作回执增加同步新生entities（最多12，半径2）、实际操作位置和存活target描述；延迟效果、消失的对象仍需后续观察，不能把任意新实体都当预期产物。容器动作查询补acceptable_count，玩家目标补实际pvp_enabled（可用时）。

`query_sites` 现在支持携带的部署物和原生坐标工具，可用action筛选原生动作。minimum_spacing从配方、部署组件或锄地原生规则读取，代替所有部署物固定间隔4。layout参数为rows/columns/spacing?/rotation?/tile?：返回固定行列cells、各点valid/reason、可用sites、间距及中心，不把阻塞格替换成散点；tile=true按包含该位置的地块中心对齐，默认间距为地块大小除以较大行列数。最多40格，所有点须在指定radius及伙伴32单位范围内，间距小于原生下限时保留阻塞原因。布局只读且不预留地图，原生自定义规则及计划内其他对象可能影响实际放置，执行仍重验。模型先分配种类、数量、比例、区域和统一行列，再按布局执行。

#### 农田、土坑与杂草

`observe(scope="farm")` 默认查 12 单位、最多 16 单位内的农田。按地块距离分页，每页最多 8 块。每块返回原生地块编号 `tx/tz`、`center/bounds`、可播种 `holes` 的句柄和世界坐标，以及 `weeds_matched/weed_prefabs`。每块最多列 16 个坑，`holes_matched` 是完整计数。按 `next_offset` 续查地块。杂草个体用 `observe(target_type="weed")`，加 `action="DIG"` 可只看当前可铲的目标。该过滤适用于所有品种，也可用于 `work_many`。若只处理指定田块，按 `bounds` 选择目标句柄。

锄地以实际 `center` 调 `query_sites(item=锄头句柄,action="TILL",position=地块中心,layout={tile=true,rows=2,columns=3})`。使用内置 3×3 网格的两排。连续两块田可把 `columns` 改为 6，`rotation=90` 可换轴。每个坑都校验农田地皮与原版间距，`sites` 只含待锄坐标，`cells` 中 `already_tilled` 和 `near_existing_soil` 可带现有 `hole` 句柄。对 `sites` 的原坐标执行 `perform_action(TILL,POINT)`，成功回执里的 `soil.handle` 可直接引用。锄地执行前会复查附近新出现的坑，避免锄塌已有坑。

指定 `action="TILL"` 时检查道具是否支持原生锄地。误传铲子等工具会返回 `till_tool_required`。

普通种子和各作物专属种子在库存中标为 `planting_action="PLANTSOIL"`，用 `perform_action(PLANTSOIL,USEITEM)` 指定空坑句柄。树种及移栽物按各自原生部署动作处理，独立于农田锄地和播种。

`execute_sequence` 上限为64个展开动作，原步骤形式继续兼容。重复块格式为 `{id,for_each:[值...],steps:[模板...]}`，值最多40、模板最多12，仅一层。模板参数可用`$each`/`$each.position`等取当前值；同一模板内的`$query.target`等引用自动按迭代命名，外部前步引用保留。未知each字段拒绝，超过64步拒绝；不支持代码、条件分支、嵌套重复、世界操作或角色委派。可一次表达多目标取放、按布局开坑/查询播种、施肥/浇水/交谈等原生动作链。首次失败即停，保留各步状态、实际产物和完成数量，仅恢复未完成部分。空动作列表不应盲取第一项，信息不足应返回模型选择。

动态查询的候选数量由回执确定。先读 `sites`，再把选择的坐标逐项放进下一次调用的 `for_each` 数组，模板的 `position` 用 `$each`。用字符串引用整个列表会在序列执行前返回 `invalid_repeat_values`。

普通容器存放现在对acceptsstacks=false按单件分槽连续执行，避免原生GiveItem整堆兜底只放入一件。完成回执count为累计实际数量，partial/remaining区分容量不足；不会用虚假的全部完成掩盖剩余。内部开关与原有中断清理沿用。

`cook(wait=false)` 在原生开煮成功后返回started=true、ready=false、station及可用剩余时间；默认wait=true保持等待并收成。模型可先启动多台设备，再按状态收成，不能把started当整个任务完成。

唤星的查询及执行前使用`Survival.IsFireClearPoint`，与营火共享FIRE_CLEARANCE和可燃/建筑/树木等阻挡条件，保留营火自身的原生地面放置校验。PVP限制不放宽。序列只读成功回执的错误query_failed已修复。

制作和建造优先使用 `make`，只需取料或准备料理时用 `collect_materials` 取料，`count` 指制作次数或锅数。游戏读取当前配方、随身库存和现场来源，只按缺额拿取。只有 `include_storage=true` 才查可访问容器。玩家指定某个箱子或某一件物品时应改用 `pickup`。回执的 `steps` 是实际步骤，`materials.mix` 是选定的四格配料，`materials.missing` 是本次取料后仍缺的数量。无合适配料时会返回原因。拿到部分材料后中断时保留进度。

单次 `make` 只处理一个目标配方。普通物品可指定制作次数，建筑每次一座。材料不足时先核对现有成品和中间品，再按实际配方计算木板、石砖、绳子、莎草纸和电子元件所需的原料。科技、权限、放置和库存仍由游戏检查。缺料看 `missing`，执行中断看 `steps` 和 `failed_step`，已经完成的动作不会自动回滚。指定单个箱子取料或精确布局仍用单项工具。

模型发来的组合动作如果包含可以独立完成的取料前段，助手会先提交这一段。回执的 `stage_boundary.deferred` 列出还没执行的步骤。模型根据最新状态决定下一阶段，助手不会自动重放余下动作。需要跨步骤引用结果或使用重复模板时保留完整序列。直接在助手窗口手动调用的序列照原样提交。


### 制作条件与结果字段

`query_recipe(kind="craft",count=N)`继续读取当前注册配方，不维护硬编码配方表。材料需求使用原Builder的ingredientmod及RoundBiasedUp，返回per_operation、总required、carried（随身归属数量）、available_for_crafting（Inventory:Has(...,true)认可的当前数量）和missing。原生范围可能包含活动物品、溢出背包或已打开的可制作容器，并排除nocrafting等；不能把所有可引用的随身内层物品都当作制作可用。

sources给出实际取料动作skill、item、count及可选destination；普通地面/箱内用pickup，归自己所有却不被制作器识别的内层物品可transfer到snapshot.handle。unavailable是分配完可见来源后的剩余缺口。materials_ready按指定批量统计普通材料；technology_status给出required/available、known/can_learn/satisfied；character_costs和technology_costs带单次/总需求及可用时的缺额，builder_tag_met标记角色限制。can_craft_now、blockers及next_step分清取料、科技、角色资源和原生额外条件。原produced兼容保留但只是预计值，另有expected_output和stage=recipe_query；实际制作成功仍以craft回执为准。

craft原生条件失败时返回同口径材料/科技状态，stage=craft_blocked及completed_operations，区分missing_materials、missing_technology、native_recipe_condition_unmet；不把材料已经齐全的其他条件失败描述成继续取料。查询科技只显示有效需求，省去大量零等级项。

批量/序列裁剪不再截掉ingredients、sources、角色/科技消耗和actions数组；超过预算时明确失败或details_omitted，不把残缺材料表当完整配方。序列最新一步保留较大的详情预算，失败返回failed_arguments；早前步骤可压缩，但保留状态、实产量及省略标记。助手回传非序列请求参数，并给execution.completed_actions汇总实际完成动作，查询估计产量不计入；模型只补做未完成部分。

保存等世界操作必须等下一条玩家原因时，助手主动问原因并结束本轮，禁止靠同轮模型循环自答。过期/不匹配也终止本轮并说明需重提，requested=true包含save_game在内全部结束，不重复请求。当前同一发言者的world_control沿用最新游戏快照，不用发令时的旧状态覆盖。上述处理不放宽原有两轮原因审查和权限。日志发现的反复approval_expired以及同轮reason_requires_next_player_message因此有明确的助手侧停止边界。


### 说话与任务结束

模型接单、插话和最终台词统一限制在 180 个字符和 600 个 UTF-8 字节以内，两者取先达到的限制。超长台词优先保留完整句子，助手不会为此重放游戏动作。玩家输入同步到游戏公屏的上限另为 150 个字符。


模型仅返回text或选择say均视为本轮最终对话。助手把say归一为一次说话并结束，不再将说话回执交给模型开启下一轮；同时出现text与say时采用arguments.text，只发送一次，保留speak开关。行动前说明应随text+身体skill一起提交，不能单独say作为下一步行动前的等待点。该规则在助手端统一执行，适用于所有适配器。

每条委托最多播报一次接单话，后续查询和动作保持安静，最后再说结果。API 工具调用只从 `_text` 读取接单话。`tool_guidance` 根据回执提醒模型核对剩余数量、重新选择物品或停止重复查询。

自动闲聊提示修正：ambient明确表示系统邀请伙伴根据当前snapshot中的身体状态、世界昼夜/季节/天气、附近环境、称谓关系与近期对话主动说一句短话，不要求玩家先发问；无可靠内容或会重复打扰时仍可静默，禁止查询/工作/续旧任务。空的ambient回复不写入历史，构造提示词时也过滤旧空回复，避免挤出真实对话或形成连续静默的示范。诊断新增ambient_started与ambient_finished(outcome=spoken/silent)，不记录聊天正文。原60～120秒触发、玩家消息后60秒冷却、忙碌/危险/网页断开门槛不变。重启助手后完整生效。

语音与启动更新：StartVoice.vbs通过隐藏启动器启动独立pythonw，CMD入口只转交后退出；退出助手窗口才执行正常服务清理。助手设置增加Whisper/Windows识别切换、离线运行库/模型准备、系统朗读音色/语速/音量及试听。Whisper依赖和small模型独立存放.local，运行阶段不联网，麦克风仍仅由明确的录音操作启动；持续识别复用模型，朗读时暂停采集并留恢复缓冲。无需改变游戏Lua或浏览器扩展。未打包模型/语音依赖，未提供声音克隆，真实麦克风准确率尚待用户验证。


### 内置指令与重物搬运

模型以前只有普通pickup，未复用内置carry_statue的重物装备/背包/骑牛及保持搬运流程。现在`pickup(target)`遇到heavy对象会通过`my_friend_body_carry.lua`调用原搬运控制器，显式固定GUID，只处理指定目标，实体失效不改搬附近另一件。仍用原CanPickUp校验，count只能1，已有其他重物时返回already_carrying_heavy。原生PICKUP已自动装备时不重复Equip，只有确认GetHeavy等于目标并完成原搬运准备才返回carrying=true及items句柄。完成后保留原轻量carry_statue保持命令，继续跟随/骑乘；新任务仍按既有接替规则处理。支持序列pickup→move_to→drop，未新增万能聊天执行接口。取消/失败只清理由该任务拥有的命令，已经拿到手的物品不会凭空删除；背包暂放和取回仍用原记录/询问流程，不自动吞并恢复权限。

观察补heavy字段；普通pickup_many扫描排除重物，显式重物targets返回heavy_requires_single_pickup。query_actions把PICKUP列为专用pickup接口，防止绕过重物控制流程。

`get_capabilities.native_commands`从当前语言及角色的内置稳定ID目录生成commands，返回coverage与interfaces。composable表示现有原子接口可组合相应操作，不承诺完全复制内置自动选点/长期策略；native_action_only仅原生动作可查询，不保证内置持续控制；not_exposed不可直接把ID当skill执行。角色专有能力另看role.actions。目录另外标出改名/宠物/换体/鬼魂复活等非普通工作入口，不推断为全部可调用。

| 内置能力 | 目前接口覆盖 |
| --- | --- |
| 跟随 | follow已接入；停止跟随、原地生活、限时等待、设置基地等模式入口尚未完整暴露 |
| 砍/挖/采收、草/树苗/树桩、种子拾取 | work/work_many/pickup_many可组合 |
| 整地、浇水、种树 | 地形/选址/原生动作可组合；内置完整自主选点与补工具策略不自动等同于已接入 |
| 整理、换装、换包、丢包、吃饭 | pickup/transfer/equip/unequip/drop/eat可组合；自主估值/保留策略由既有模块及模型规划分别约束 |
| 晾肉、石果、香蕉/猴尾草/海带等采集 | 使用容器、工作与原生动作组合；特殊环境和长期流程需按原生条件查询 |
| 雕像/棋子等重物 | 用 pickup 搬起指定重物，然后移动并放下 |
| 坐下 | interact(SITON)已接入并确认坐稳；起身存在原生动作和新任务接替，但专用停止命令未单独暴露 |
| 钓鱼、骑牛/下牛、传送塔 | 仅原生动作层部分覆盖，持续钓鱼、绑定牛选择及塔访问控制器未完整结构化接入 |
| 探图、停钓、基地/等待模式 | 尚缺相应结构化持续/模式入口 |
| 改名、领养宠物、告别/换体、鬼魂复活 | 尚未作为通用模型工具开放；继续走内置指令和原权限/生命周期流程 |
| 角色专属操作 | get_capabilities.role.actions现有目录接入；automatic仍是被动支持，不能当指令 |

网页回复漏读修复：div/span路径不再要求某个单独文本节点包含完整nonce，改为在有界倒序遍历中检查最多24层祖先，拼接可见文本后解析。语法高亮/富文本拆开request_id值、深层消息结构可被识别；解析前过滤隐藏后代，不接受隐藏候选覆盖可见回复。仍只读DOM、严格匹配当前nonce和协议键，保持回复稳定等待、超时与回传确认，不重发提示词或执行过期动作。新增request_seen元数据（只表示页面见到当前编号，不证明回复有效），超时区别“未见编号”和“见到编号但未拼出有效JSON”。不记录正文/编号/凭据。定向回归包含用户给出的JSON在拆分节点/深层包装及隐藏同号干扰场景中的读取和result确认；真实站点DOM尚待刷新后验证。更新需重载扩展、刷新模型页，重启助手以读取新诊断字段。


## 组合任务、明确选料和物品归属

模型回复新增可选 `plan`：`goal`字符串、`constraints`/`remaining`字符串列表、`bindings`对象名→句柄映射。每次完整替换任务笔记，省略保留；助手在同一玩家任务的下一轮通过 `task_plan` 回传。笔记最多4000 UTF-8字节、列表/映射最多16项，只作模型记忆，不执行、不覆盖真实回执、不延长句柄有效期、不存档；新任务清空。旧回复格式兼容。浏览器扩展需要重新加载并刷新模型页面，才能接受新增字段。

观察新增 `can_store`、`backpack`、`location`、`container`、不可存放物的 `delivery=drop_near_recipient`；采摘物公布 `pick_product/pick_count`，食材公布实时 `cooking_tags`，可烤物公布 `roast_product`。`drop/unequip/equip`回执给出物品当前描述；不能存入普通库存的物品在transfer准备阶段返回明确原因，不误报玩家背包满。换包需先固定旧/新包句柄，将旧包放在玩家附近，再拾取新包并核实自动装备；包内物品不自动倒出。

`work`的可携带原料必须先在地面；返回随身实际增量 `gained`、可引用 `items`、附近新增/增量 `ground_items`。这些地面物品只表示观察变化，需核对种类，不保证都是该动作产出；结果有界，截断标记 `limited`，不足时补观察。只在动作开始/完成扫描，不增加帧循环扫描。

`query_recipe(kind=cook,query,count,ingredients)`新增可选四格prefab数组，重复材料重复填写；可在材料尚未取得时验证组合，按实时配方优先级排除可能做出其他菜的组合，不抽随机数。`valid_mix`仅证明组合，`materials_ready`表示请求全部锅数所需材料已随身；`mix`是一锅四格、`ingredients`是总需求/缺额、`sources`是实际外部取料步骤、`unavailable`是仍须采集加工的量，并返回可观察的锅。省略ingredients保留原自动选料方式。

`cook`新增同名四格数组，固定每锅选料，仍一次一锅、原生开锅/放料/烹饪/收成。玩家明确指定肉干时显式配料允许新鲜肉干，仅当前有效的Body cook动作使用该例外；自主选食、自动选料、保留物、珍贵材料和其他原食物约束保持。二锅任务按缺额采摘、落地加工、拾取材料、取肉干、cook与transfer组合；每份真实交付后扣除剩余目标，不因失败重新制作已交付的部分。


## DeepSeek API 接入

桌面助手默认 `provider=auto`，读取根目录 `AssistantAPI.json`，有 Key 使用 DeepSeek API，无 Key 使用网页。Linux 专服脚本的 `auto` 选择 DeepSeek API，`provider` 或命令行可显式选择模式。配置可填写六位 `pair_code`，留空沿用 `.local/settings.json`。支持 `--config` 和 `MY_FRIEND_ASSISTANT_CONFIG` 指定文件位置。API Key 由助手通过 HTTPS Authorization 发往 api.deepseek.com，不进入游戏 RPC、日志或网页扩展。发布导出使用代码默认值生成空配置。

助手每次请求 `/chat/completions` 都会带上公共说明、当前允许的工具和本轮上下文。相同前缀可能命中服务端缓存。模型可并列发起最多 8 个独立只读调用，助手合并成一次 `query_batch`，再按各自的调用编号返回结果。身体动作每轮只选一个工具，多步操作交给 `execute_sequence` 在游戏里按序执行。顶层 `_text` 是行动前的台词，`_plan` 是任务笔记。下一次请求用 `tool_call_id` 对应游戏回执，并带上快照变化和同一段工具对话的 `reasoning_content`。对话过长时用原要求、当前快照、任务笔记和执行摘要接续。

助手会在执行前检查 `query_batch` 和 `execute_sequence` 各子步骤的参数，包括循环模板。参数错误会标出字段位置，让模型纠正一次。引用的实际值、实体状态和权限由游戏在执行时核对。输出被截断或模型调用了未授权的工具时，本次动作会被拒绝。网络结果不明时不会自动重发。

助手界面显示最近请求的输入、输出、服务端报告的缓存命中量，以及启动以来的累计 token。命中量已包含在输入中。`bridge.log` 记录每次请求的用量和成功决策的耗时，参数纠错也计入用量。API 主动闲聊默认关闭。

## 扫描分页、基地与所在区域

每次伙伴状态快照的 `world` 提供 `kind`（`surface` 地表、`caves` 洞穴、`unknown` 其他世界）、原始 `prefab`（原版为 `forest` 或 `cave`）和可用时的 `shard_id` 字符串。字段取自伙伴所在分片的主模拟，天气字段沿用原结构；地表海洋和岛屿仍属 `surface`。发言者是否与伙伴同分片另看 `speaker.same_shard`。API 与网页模式共用这组数据。

`observe` 普通实体查询以伙伴为中心，默认和最大均为 32 单位（约 8 块地皮），可传较小半径，每页最多 40 个实体。返回 `scope/filter/position/radius/observed_at`、`matched/returned/entities_limited` 及续页用的 `next_offset`。保持范围和过滤条件，传 `offset=next_offset` 续查。移动或世界变化可能改变后续页。查冰箱用 `scope=containers,filter=icebox,contents=true`，filter 匹配容器名或 prefab。内容另受每箱每页 20 条及每次查询总计 64 条限制。读取后续内容时，用 `scope=containers,contents=true,container=容器句柄,contents_offset=contents_next_offset`，服务端会重新检查可见距离和容器权限。地形网格查询仍默认半径 8、最大 16。

批查预算总计约 18 KB，独立 observe 也按 18 KB 裁剪。超预算时先精简详情，再缩减箱内物品并更新 `contents_next_offset`，优先保留容器身份和位置。仍放不下时缩短实体页并更新 `next_offset`。`details_limited/contents_limited/truncated/limited` 表示数据不完整。同一批请求的同半径实体查询与配方查询共享一次实时发现。配方查询先找缺额相关物资，再限制对外返回数量，普通展示页不会挡住后面的相关物资。

游戏在收到玩家消息和结束顶层动作时刷新 `snapshot.environment`。它覆盖 32 单位内的可见实体，排除特效、隐藏实体和已有归属的物品。每个实体只归入一个类别。`total` 是总数，`resources` 另列同平台可砍的树、矿物和可采摘植物的统计。可见物品保留各自的句柄、坐标、数量、耐久和适用属性。若模组实体无法返回某项详情，仍保留句柄和位置，用 `details_limited` 标记。

同类实体的公共字段放在 `shared`，每个实例在 `rows` 中占一行，按 `columns` 读取各列。单个对象直接使用原字段。游戏到助手的大包可以拆分发送，完整重组后才交给模型。显式查询的结果仍按游戏侧分页，助手保留本页每一条记录和后续页的位置。

箱子、冰箱、盐盒等在现场只展示外部信息。找料理材料可以先查 `{"kind":"cook","query":"meatballs"}`。如果随身和地面物资不够，再查 `{"kind":"cook","query":"meatballs","include_storage":true}`，返回配方所需物资的来源，`storage_checked` 标明是否纳入容器。制作查询也支持该开关。需要查看具体内容时用 `observe` 的 `contents=true`，仍受距离和权限限制。

较长的序列回执优先保留末尾步骤，较早的动作见 `execution.completed_actions`，中断批次的实际进度见 `execution.partial_batches`。同一批次在回执和摘要中只计一次。

常规snapshot新增 `base/home/location`，API和网页均传递。`base.known=true`时给出source（manual/automatic）、position、radius、distance、at_base、return_distance、phase、complete；at_base按现有基地设施范围判断（手动基地32，自动基地34），与自主返家距离（手动30、自动12）区分。known=false仅表示当前分片无可用基地记录，不证明位于野外。home公布驻留mode/范围/距离，hold或roam不能当作玩家指定基地。不执行EnsureBase、创建地点或扫描整座基地。

`location`只查询脚下tile与当前拓扑节点，提供tile.id/name、topology.index/id/task/room/layout/tags，以及有原生依据时的region.id/source。复用原版ConvertTopologyIdToData，当前节点数据可识别沼泽、草原、桦树林/猪王区域、蜜蜂区域、月岛、寄居蟹岛、猴岛、普通/龙蝇/绿洲沙漠等；人工地皮不代表地形区域，洞穴MonkeyMeadow不识别为猴岛，未知模组区域只返回原始信息。on_platform说明是否站在平台，world说明当前世界prefab。显式terrain观察也附当前location，周围地块细节仍按需查询。无全地图遍历、远端节点/实体扫描或额外定时器，不改存档和跨分片记忆。

## 建造、赶路与接续任务

- `craft(mode="prepare")` 用原版 Builder 预制作，扣一次材料并保留一份待放建筑。可带 `station` 指定查到的科技站。到目的地选址后用 `craft(mode="place", position=…)` 落地。已有明确近处坐标时默认 `auto` 连做两步。受阻时已准备的建筑可换点重试。快照 `prepared_builds` 和配方 `prepared` 显示余下待放项。选址 `layout={ring:N}` 在给定半径上校验一圈位置并保留被阻挡的格。
- `snapshot.mobility` 和附近目标的 `surface` 区分 `land`（含可走的码头）、`boat`、`water`、`unknown`，`platform` 是当前船的句柄。目标的 `distance` 是采样时距伙伴的水平距离。用 `observe(target=句柄,radius=32)` 刷新单个目标，无需重新扫周围。目标超出范围或被收起时返回 `target_out_of_view`。
- `move_to` 复用长途导航，可指定陆地/船面位置、目标或 `shore`。船面坐标随船移动。已知浮动物品直接 `pickup`，游戏按原版拾取距离选择可走岸边、码头或船面并尝试原版跳船。其他普通近身动作共享陆地/船面接近，原有权限、距离与原版动作条件照常校验。`no_surface_in_reach` 表示目标附近无可站立点，`no_boarding_point`/`boat_unreachable` 表示当前过不去。远海需要船或目标先移近，`move_to` 不负责划船。
- 共享储物如恶液箱返回实体开口和实际内容。取物时传 `pickup.container`。无限堆叠按本次数量拆分，剩余物品留在原槽。
- 玩家描述的 `ghost` 用于区分复活和物品交付。普通移交拒绝鬼魂，`revive` 使用游戏的告密之心复活动作和既有鬼魂就绪检查。
- 空锅可分别调用 `cook(wait=false)` 开火，再用 `harvest(wait=true, recipe=…)` 等待并收取各锅。最新回执中的 `started`、`prepared`、`placed` 分别对应不同阶段。
- 同一游戏连接中，助手按发言者保存有界的 `last_task`，包含上一任务的目标、剩余和精简回执，供明确追问或续做。活跃任务的 `task_plan` 可保留句柄，跨轮任务笔记不保存结构化句柄绑定。API 连续工具调用只追加变化的快照字段，网页每轮仍有完整快照。

## 连续任务、定向感知与句柄

已确定的多步任务默认交给 `execute_sequence`，游戏端逐步执行，只在整段完成、首个失败或中断时回传终态。步骤内可查询，并用 `$步骤ID.字段` 引用实际结果；无需为掉落句柄和选址各等一次模型。`work(drop_prefab="dug_grass")` 只绑定当前目标在伙伴本次原生劳动动作中发出的对应掉落，返回 `drop.handle`；缺失则报 `expected_drop_missing`，不会替拿附近旧物。监听在结束、失败和取消时清理。掉落被拿走、移除或合并后，原实体句柄可能失效，按实际库存/地面状态补查。

移植普通草可一次提交：`work(DIG,drop_prefab=dug_grass)` → `pickup(target=$dig.drop.handle,count=1)` → `query_sites(item=$take.items.1.handle,position=指定点,exact=true)` → `perform_action(DEPLOY,POINT,item=$take.items.1.handle,position=$site.sites.1.position)`。步骤 ID 依次为 `dig/take/site/plant`。没有合法位点或取放数量不足会停在相应步骤，回传已完成项和实际缺额；下一轮只处理未完成部分。仍保留权限、工具、生存和 busy 边界。

工具齐备时，砍 20 棵树直接用 `work_many(action="CHOP",target_type="tree",count=20)`。按数量工作时默认在起点 32 单位内找目标，按当前位置就近访问。自动选树时，失效目标可以从本批候选中补足。尚未动斧就遇到目标丢失、不可砍或无法到达等失败，最多跳过三次。显式指定 `targets` 时只处理列表中的实体。缺工具、危险和玩家接管仍会停止工作。

`count` 可填 1 至 40，省略时尽力处理本批找到的全部目标。回执中的 `requested/targets/remaining` 分别是要求数、完成数和剩余数。`work_units` 是动作次数。砍完 7 棵后斧头坏了，补好工具只需再砍 13 棵。地面掉落物另行拾取。指定区域或品种时可先用 `observe(action="CHOP",target_type="tree")` 在分页前筛选，其他劳动支持 `MINE/DIG/HAMMER/PICK/HARVEST`，杂草筛选用 `target_type="weed"`。

`query_sites(exact=true,position=…)` 只检查指定点，地皮部署物仍按原生地块中心吸附；省略 `exact` 时会先检查指定中心，再搜索周围候选。`requested_site` 提供 `valid/reason`、地皮 `tile`、`surface/passable/plantable`（原版接口可用时）、`ground_target_blocked`、原生最小间距，以及最近四个 `nearby_obstacles` 的位置、距离、部署间距和物理半径。`obstacles_matched/obstacles_limited/obstacles_radius` 说明上下文边界；附近对象不一定是真正阻挡物，最终结论仍来自原版建筑/部署检查。执行前再次检查，`placement_blocked` 回执附现场信息；已拾取物和已预制作建筑保留供恢复。

`observe(scope="scene",position={x=...,z=...},radius=6)` 查看目标坐标周围的可见对象，包括松散物品、作物、杂物、墙、地洞和其他物理对象。省略坐标时以伙伴为中心，默认半径 8，最大 16。实体仍须距伙伴不超过 32 单位，覆盖不足用 `area_clipped` 标记。结果按距查询中心排序，可用 `next_offset` 续页。实体返回已有的 `work/pickable` 和场景标记、物理半径及部署半径。建造、锄地或部署的布局遇到原生位置校验失败时，`blocked_site` 提供第一个受阻点和附近对象，后续可对该坐标查现场。场景对象是判断线索，实际可放置性由原版检查确定。

句柄取消原来的 90 秒时间期限，同一连接内实体仍有效且未被缓存淘汰时可持续使用。缓存仍最多 2048 条；已接受序列固定所引用的有效身份，即使普通缓存淘汰也能在该序列中解析。实体移除、堆叠合并或重新连接仍可能使旧句柄失效；移动、位置变化和权限变化由每次动作重新校验，不会把旧句柄改指向附近另一件物品。句柄、固定身份和序列引用不进入存档。


### 跨分片连接与客户端配对

同一房间内可从地表连接洞穴伙伴，或反过来，首次配对无需同分片。本机API/网页助手经真实玩家电脑中继；云服常规API由伙伴分片直接连接，在线玩家可全部位于另一分片；管理员客户端模式可跨分片，但持续验证管理员身份。两种模型方式共用游戏权限，不能借传输方式安排领队之外的工作。

玩家发言时，网页和 API 的模型快照用 `speaker` 提供当次发言者的公屏名字、实际角色、鬼魂状态和生命、饱食、理智。同分片还提供位置和可查询句柄。名字优先取自服务器客户端名单，状态取自发言时的真实实体。伙伴本身的状态在快照顶层，领队在 `leader`。

`nearby_players` 是伙伴在当前分片 32 单位内的玩家名单，包括鬼魂。助手按 `userid` 标记 `is_speaker`，同名玩家分别列出。普通决策可从 `environment.players` 读取详细状态，工作中的插话也带有附近名单。远程发言者不会因为发言而进入附近名单。`world_control.players` 仅用于核对在线身份。

玩家、伙伴或双方变鬼均可保持对话和重新配对。伙伴死亡使旧任务失效，迟到的命令返回 `superseded`。死亡期间新身体动作返回 `companion_dead`，复活后可接新任务。同分片的鬼魂跟随和伙伴复活请求仍走内置指令。

远端连接的传输快照用 `owner.same_shard=false`，远端发言用 `speaker.same_shard=false`。来源分片提供真实玩家身份和状态。动作仍在伙伴分片执行；跨分片follow、直接递物和需本地玩家的能力仍会失败。助手请求附近私聊返回nearby_chat_other_shard，切换公共频道后可用。换分片结束旧任务，由原自动重连重新发现，旧模型计划不会自动重放。

网页码沿用旧设置后存入当前用户数据目录并跨模组副本复用；首次配对后扩展可恢复已选页面，更新时需允许新增scripting权限。头像配置支持当前246个原版聊天图标（含空头像），不改变Body工具参数或说话频道。
