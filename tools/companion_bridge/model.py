"""Shared provider prompt and bounded JSON decisions; no executable model output."""
import json
from pathlib import Path

from .capabilities import NAMES, slim_schema
from .personas import instruction
from .diagnostics import LOG
from .speech_language import reply_instruction, reply_language

READS = {"observe", "query_recipe", "query_sites", "query_actions", "query_batch", "get_capabilities", "get_action_status"}


def model_instructions():
    return Path(__file__).with_name("model_instructions.md").read_text(encoding="utf-8").strip()


def bounded_speech(value):
    """Limit player-facing dialogue only. Never alter tool data or replay a job."""
    if not isinstance(value, str):
        raise ValueError("模型台词格式错误")
    if len(value) <= 180 and len(value.encode("utf-8")) <= 600:
        return value
    LOG.info("speech_shortened characters=%d bytes=%d", len(value), len(value.encode("utf-8")))
    prefix = value[:179].encode("utf-8")[:597].decode("utf-8", errors="ignore").rstrip()
    end = max(prefix.rfind(mark) for mark in "。！？.!?\n")
    return prefix[:end + 1] if end >= len(prefix) // 2 else prefix + "…"


def tool_guidance(results):
    """Short, deterministic advice from actual receipts. No guessing player intent."""
    if not results:
        return {}
    last = results[-1]
    details = last.get("result") or {}
    if not isinstance(details, dict):
        return {}
    hints = {}
    if last.get("skill") in ("work", "work_many") and last.get("status") == "completed":
        hints["next"] = "核对本次产物，结合玩家限制主动收拢并交付或归仓。drops 按品种列出仍在地面的掉落句柄，旧物不要混拿。"
    if last.get("stage_boundary"):
        hints["next"] = "本次只提交了当前阶段。先看回执和最新库存，deferred 尚未执行，确认前提后再继续。"
    if last.get("skill") == "make":
        if last.get("status") == "completed":
            hints["next"] = "制作或建造已完成。核对成品和玩家交付要求，不要再次制作。"
        elif details.get("missing"):
            hints["missing"] = details["missing"]
            hints["next"] = "材料缺额已经算出。按具体缺口取用、采集或加工，条件改变后再制作，不要再查同一配方。"
    if last.get("skill") == "collect_materials":
        if last.get("status") == "completed":
            hints["next"] = "取料阶段结束，尚未制作。按实时库存和位置继续建造或烹饪，料理沿用 materials.mix。"
        elif last.get("reason") == "missing_materials":
            hints["next"] = "核对 materials.missing，只解决缺少的原料或中间品。已取到的材料不要再拿。"
    if last.get("skill") in READS:
        # Keep a short query trail even when the raw context has been compacted.
        trail, signatures = [], set()
        for event in reversed(results):
            if event.get("skill") not in READS or len(trail) >= 6:
                break
            args = event.get("arguments") or {}
            calls = args.get("queries", []) if event["skill"] == "query_batch" else [event]
            signature = [(q.get("skill"), q.get("arguments", {})) for q in calls if isinstance(q, dict)]
            signatures.add(json.dumps(signature, sort_keys=True, ensure_ascii=False))
            trail.append([name for name, _ in signature if name in READS])
        if len(trail) >= 2:
            hints["recent_reads"] = trail[::-1]
            hints["next"] = "已有足够信息就执行或答复。只查仍缺少的具体条件，续页用返回的偏移量。"
            if len(signatures) < len(trail):
                hints["repeated_query"] = "已重复查询，条件未变时不要重查同一页。"
        if last["skill"] == "query_recipe" and details.get("storage_checked") is False and not details.get("pending"):
            if details.get("valid_mix") is False or any(n > 0 for n in (details.get("unavailable") or {}).values()):
                hints["next"] = "目前只查过随身和地面。若允许从箱子取料，用原配方参数加 include_storage=true 查缺料。"
        if last.get("reason") == "unknown_handle:container":
            hints["next"] = "旧容器句柄无效。从 environment.containers 选实际句柄，或按配方直接 collect_materials。"
        if last["skill"] == "query_batch":
            failures = [{"id": q.get("id"), "reason": q.get("reason")} for q in details.get("results") or []
                        if isinstance(q, dict) and q.get("status") == "failed"]
            if failures:
                hints["failed_queries"] = failures[:8]
        reasons = {last.get("reason"), *(row["reason"] for row in hints.get("failed_queries", []))}
        if reasons & {"target_out_of_view", "unknown_handle:target"}:
            hints["next"] = "不要再查同一个旧句柄。按最新环境和本批成功结果重新定位，核对目标身份。目标已消失且没有新线索就说明情况。"
        elif "scene_action_has_no_item" in reasons:
            hints["next"] = "SCENE 只传 target。用物品操作实体选 USEITEM，用物品操作坐标选 POINT。可省略 mode 查询可用动作。"
        return hints

    step = last
    if last.get("skill") in ("execute_sequence", "make", "collect_materials") and details.get("steps"):
        step = details["steps"][-1]
    reason = step.get("reason") or last.get("reason") or ""
    skill = step.get("skill")
    effect = step.get("result") or {}
    if not isinstance(effect, dict):
        return hints
    if reason in ("inventory_full", "inventory_full_or_equipment_slot_occupied", "destination_full"):
        if skill == "transfer" or skill == "move_items" and effect.get("mode") == "deliver":
            hints["next"] = "接收方装不下或不接收此物。保留未交付物，说明已交数量，请玩家腾位置或指定其他去处。"
        else:
            hints["next"] = "查看 inventory_space，优先把非必需物资存入合适的箱子，或制作时用 make(allow_stow=true)。不要继续拾取相同物品或擅自丢弃。"
    elif reason == "native_action_unavailable":
        hints["next"] = "核对回执里的 actions 或用 query_actions 查实际动作。按返回的 action 和 mode 操作，保留坐标、物品和点击方式，别重复失败组合。"
    elif reason in ("station_target_mismatch", "explicit_hammer_targets_required"):
        hints["next"] = "拆除目标与玩家说的设施不符或不够明确。停止拆除，确认目标，不要改敲其他设施。"
    elif reason == "unknown_handle:container":
        hints["next"] = "容器句柄失效。只用最新现场里的实际容器句柄；按配方取料可直接调用 collect_materials。"
    elif reason in ("unknown_handle:item", "item_not_carried", "item_lost", "item_moved"):
        hints["next"] = "堆叠或移动后旧句柄可能失效。从最新 snapshot.inventory 重新选 item。普通物资可按 prefab 和数量交付。"
    elif reason == "missing_tool":
        hints["next"] = "先核对 tool_actions 和 durability。需要制作就查 query_recipe，补好工具后只做 remaining。"
    elif reason in ("insufficient_targets", "insufficient_items"):
        hints["next"] = "核对剩余数量、范围和当前库存。没有新来源不要原地重试，不得擅自扩大指定区域。"
    elif not last.get("stage_boundary") and skill in ("pickup", "pickup_many") and step.get("status") == "completed":
        hints["next"] = "核对 picked 和最新库存。按玩家要求交付，普通采集成果主动归仓。无合适空箱且有余料时可建普通箱。"
    if effect.get("remaining") or effect.get("partial"):
        hints["progress"] = {k: effect[k] for k in ("mode", "prefab", "requested", "targets", "count", "remaining") if k in effect}
    return hints


def validate_plan(value):
    """Bounded notes, never executable instructions or authority over game state."""
    if not isinstance(value, dict) or set(value) - {"goal", "constraints", "bindings", "remaining"}:
        raise ValueError("任务笔记格式错误")
    if len(json.dumps(value, ensure_ascii=False).encode("utf-8")) > 4000:
        raise ValueError("任务笔记过长")
    if "goal" in value and not isinstance(value["goal"], str):
        raise ValueError("任务目标必须是文字")
    for key in ("constraints", "remaining"):
        if key in value and (not isinstance(value[key], list) or len(value[key]) > 16
                             or any(not isinstance(item, str) for item in value[key])):
            raise ValueError("任务步骤必须是文字列表")
    if "bindings" in value and (not isinstance(value["bindings"], dict) or len(value["bindings"]) > 16
                               or any(not isinstance(k, str) or not isinstance(v, str) for k, v in value["bindings"].items())):
        raise ValueError("任务对象必须是名称到句柄的映射")
    return json.loads(json.dumps(value))


def execution_summary(results, keep_arguments=True):
    completed, partial_batches = [], []
    batch_index = 0
    for receipt in results:
        details = receipt.get("result") or {}
        entries = [receipt]
        if receipt.get("skill") in ("execute_sequence", "collect_materials", "make") and isinstance(details, dict):
            entries = list(details.get("steps") or [])
            if details.get("in_progress"):
                entries.append({**details["in_progress"], "status": receipt.get("status"), "reason": receipt.get("reason")})
        for entry in entries:
            effect = entry.get("result") or {}
            if entry.get("skill") in {"work_many", "pickup_many", "move_items"} and isinstance(effect, dict):
                batch = {k: effect[k] for k in ("action", "target_type", "prefab", "mode", "requested", "targets", "remaining",
                                               "work_units", "count", "picked", "partial") if k in effect}
                args = entry.get("arguments") or {}
                batch.update({k: args[k] for k in ("action", "target_type", "filter", "radius") if k in args})
                batch_index += 1
                batch["batch_index"] = batch_index
                if entry.get("status") == "completed":
                    completed.append({"skill": entry["skill"], **batch})
                elif batch.get("targets") or batch.get("work_units") or batch.get("count"):
                    partial_batches.append({"skill": entry["skill"], "status": entry.get("status"),
                                            "reason": entry.get("reason"), **batch})
                continue
            if entry.get("status") == "completed" and entry.get("skill") not in READS and entry.get("skill") != "say":
                if isinstance(effect, dict):
                    keys = ("recipe", "prefab", "action", "target_prefab", "count", "operations", "produced", "position", "partial", "remaining",
                            "prepared", "placed", "started", "ready", "revive_started", "emote")
                    if keep_arguments:
                        keys += ("item", "item_state", "target", "station")
                    completed.append({"skill": entry.get("skill"), **{k: effect[k] for k in keys if k in effect},
                                      **({"arguments": entry["arguments"]} if keep_arguments and entry.get("arguments") else {})})
    return {"completed_actions": completed[-64:], "partial_batches": partial_batches[-12:],
            "limited": len(completed) > 64 or len(partial_batches) > 12}


SCENE_LABELS = {"players": "玩家", "bosses": "首领", "creatures": "生物", "items": "地面物品",
                "containers": "容器与锅", "buildings": "建筑", "plants": "植物",
                "workables": "可开采物", "other": "其他"}


def pack_environment(environment):
    """Factor common fields without dropping entities or rounding coordinates."""
    if not isinstance(environment, dict):
        return environment
    scene = dict(environment)
    for category in SCENE_LABELS:
        records = scene.get(category)
        if not isinstance(records, list):
            continue
        groups = {}
        for record in records:
            if not isinstance(record, dict):
                continue
            # Contents are available only in an explicit query receipt.
            record = {k: v for k, v in record.items() if k != "contents"}
            key = (record.get("prefab"), tuple(sorted(record)))
            groups.setdefault(key, []).append(record)
        packed = []
        for group in groups.values():
            if len(group) < 3 or category in {"containers", "players", "buildings"}:
                packed.extend(group)
                continue
            first = group[0]
            common = {k: v for k, v in first.items() if k not in ("handle", "position", "distance")
                      and all(item[k] == v for item in group[1:])}
            columns = [k for k in ("handle", "position", "distance") if k in first]
            columns += sorted(first.keys() - common.keys() - set(columns))
            packed.append({"shared": common, "columns": columns,
                           "rows": [[item[k] for k in columns] for item in group]})
        scene[category] = packed
    return scene


def situation(snapshot):
    """Useful live facts for any task, without inventing a new objective."""
    env = snapshot.get("environment") or {}
    facts = {}
    if (snapshot.get("inventory_space") or {}).get("free") == 0:
        facts["no_empty_slot"] = True
    if snapshot.get("blockers"):
        facts["blockers"] = snapshot["blockers"]
    for stat in ("health", "hunger", "sanity"):
        value, maximum = snapshot.get(stat), snapshot.get(stat + "_max")
        if isinstance(value, (int, float)) and isinstance(maximum, (int, float)) and maximum > 0 and value < maximum * .4:
            facts[stat + "_low"] = True
    for group in SCENE_LABELS:
        for item in env.get(group) or []:
            if not isinstance(item, dict) or not item.get("handle"):
                continue
            if item.get("fire") or item.get("burning"):
                key = "fire"
            elif group == "players" and item.get("ghost"):
                key = "ghost_players"
            elif item.get("prototyper"):
                key = "technology"
            elif item.get("cooking"):
                state = item["cooking"]
                key = "ready_pots" if state.get("ready") else "cooking_pots" if state.get("running") else "idle_pots"
            elif item.get("accessible") and (item.get("capacity") or {}).get("free", 0) > 0:
                key = "storage_with_space"
            else:
                continue
            if len(facts.setdefault(key, [])) < 4:
                facts[key].append(item["handle"])
    return facts


def nearby_players(snapshot):
    """Keep a compact, explicit roster ahead of the potentially large scene."""
    players = snapshot.get("nearby_players", (snapshot.get("environment") or {}).get("players"))
    if not isinstance(players, list):
        return None
    speaker = snapshot.get("speaker") or {}
    result = []
    for player in players:
        if not isinstance(player, dict) or player.get("same_shard") is False:
            continue
        row = {k: player[k] for k in ("name", "userid", "prefab", "handle", "distance", "ghost") if k in player}
        row["is_speaker"] = bool(speaker.get("same_shard") is not False and speaker.get("userid")
                                 and player.get("userid") == speaker["userid"])
        result.append(row)
    return result


def context_data(context, request_id=None):
    snapshot = dict(context.get("snapshot", {}))
    # The bridge keeps transport metadata internally. Present one current
    # speaker to the model even when another player is relaying the request.
    snapshot.pop("transport_owner", None)
    roster = nearby_players(snapshot)
    if roster is not None:
        snapshot["nearby_players"] = roster
    if "environment" in snapshot:
        snapshot["environment"] = pack_environment(snapshot["environment"])
    if snapshot.get("speaker") is not None:
        snapshot.pop("owner", None)
    order = ("speaker", "nearby_players", "leader", "can_work", "name", "character", "prefab", "ghost", "dead",
             "hunger", "sanity", "health", "chat_channel", "temperature", "moisture",
             "world", "location", "base", "mobility", "environment", "position", "inventory", "prepared_builds")
    ordered = {key: snapshot[key] for key in order if key in snapshot}
    ordered.update({key: value for key, value in snapshot.items() if key not in ordered})
    turn_phase = context.get("turn_phase") or ("continuation" if context.get("results") else "input")
    text_field = "original_request" if turn_phase == "continuation" else "utterance"
    data = {"request_id": request_id, "input_kind": context.get("input_kind"), "reply_language": reply_language(context),
            "turn_phase": turn_phase, text_field: context.get("utterance"), "snapshot": ordered,
            "task_plan": context.get("task_plan", {}),
            "results": context.get("results", []), "history": [{**{k: v for k, v in entry.items() if k != "speaker"},
                         "speaker": {k: v for k, v in (entry.get("speaker") or {}).items() if k in ("name", "userid", "same_shard")}}
                        for entry in context.get("history", [])
                        if entry.get("kind") != "ambient" or entry.get("assistant")],
            "tools": context.get("tools", [])}
    if context.get("turn_id") is not None:
        data["turn_id"] = context["turn_id"]
    if context.get("last_task"):
        data["last_task"] = context["last_task"]
    data["execution"] = execution_summary(context.get("results", []))
    data["situation"] = situation(context.get("snapshot", {}))
    guidance = tool_guidance(data["results"])
    if guidance:
        data["tool_guidance"] = guidance
    if context.get("followups"):
        data["followups"] = context["followups"]
    if context.get("stage_context"):
        data["stage_context"] = context["stage_context"]
    if context.get("action_only"):
        data["action_only"] = "读取阶段结束。利用已有信息做有把握的下一步。信息不足、只需回答或涉及不确定目标时直接用文字回复。"
    if context.get("finish_only"):
        data["finish_only"] = "连续操作未取得新进展。仅用文字说明已完成部分、当前阻碍和需要玩家提供的条件，禁止调用任何工具。"
    if context.get("results_limited"):
        data["results_limited"] = True
        data["execution"]["limited"] = True
    if request_id is None:
        data.pop("request_id", None)
    return data


def work_chat_prompt(context, request_id):
    """One side conversation without action tools or another player's task history."""
    data = {key: context[key] for key in ("utterance", "speaker", "work", "can_change", "history")}
    snapshot = context["snapshot"]
    data["nearby_players"] = nearby_players(snapshot)
    data["companion"] = {k: snapshot[k] for k in ("name", "world", "ghost", "dead") if k in snapshot}
    return ("你在饥荒联机版里边工作边听玩家说话。用角色口吻回答这条新消息。"
            "本条消息来自 speaker，按 userid 区分玩家。nearby_players 是你身边32单位内的玩家，is_speaker 标记本人。"
            "same_shard=false 表示对方在另一个世界，你看不到对方周围。"
            "只判断当前 utterance 的意图，其他字段是背景，不能当成新命令。"
            "问候、闲聊、假设或意图不清用 chat。问进度时依据 work.progress_info 说明上次动作、缺口或卡点，没有实际进展就直说。问句中也有明确催促或纠正时，优先 append，把要求带回主任务。"
            "can_change 为真时，催促、纠正原任务、要求直接行动或补充要求用 append，明确要求立即换任务用 replace，"
            "明确要求停止当前任务用 stop。说别停、继续干或问什么时候停属于 chat。"
            "can_change 为假时只能 chat，不透露其他玩家的委托。不能调用动作，不能声称已完成。回复最多180字符且不超过600个UTF-8字节，尽量在80字内。"
            "只返回一个 json 代码块，格式为 "
            '{"request_id":"原样填写下方编号","arguments":{"intent":"chat"},"text":"简短回答"}。'
            "本轮编号为 " + request_id + "。"
            "intent 按实际情况替换，replace 时 text 留空。\n"
            + instruction(context["snapshot"]) + "\n" + reply_instruction(context) + "\n" + json.dumps(data, ensure_ascii=False, separators=(",", ":")))


def prompt(context, request_id):
    if context.get("input_kind") == "work_chat":
        return work_chat_prompt(context, request_id)
    data = context_data(context, request_id)
    data["tools"] = slim_schema(data["tools"])
    prefix = "助手回执，续接原任务。\n\n" if data["turn_phase"] == "continuation" else ""
    return (prefix + model_instructions() + "\n\n当前角色语气：\n" + instruction(context.get("snapshot", {}))
            + "\n" + reply_instruction(context) + "\n\n本次请求数据（JSON）：\n" + json.dumps(data, ensure_ascii=False, separators=(",", ":"))
            + "\n\n请输出一个标记为 json 的代码块，内含一个 JSON 对象。原样复制 request_id，可选键为 text、skill、arguments、plan。"
              "每轮最多一个顶层 skill。聊天用 text，静默仅 request_id。代码块外留空。"
              r"请求数据中的 \u0024 是美元符号的 JSON 转义。").replace("$", r"\u0024")


def parse_decision(raw, request_id):
    if not isinstance(raw, str) or len(raw.encode("utf-8")) > 32768:
        raise ValueError("模型返回内容过长或不是文字")
    # Ignore surrounding prose, but never evaluate code. Select the object with
    # this unique nonce, not an example or an earlier reply on the same page.
    decoder = json.JSONDecoder()
    for index, char in enumerate(raw):
        if char != "{":
            continue
        try:
            value, _ = decoder.raw_decode(raw[index:])
        except ValueError:
            continue
        if not isinstance(value, dict) or value.get("request_id") != request_id:
            continue
        if set(value) - {"request_id", "text", "skill", "arguments", "plan"}:
            continue
        skill, arguments, text = value.get("skill"), value.get("arguments", {}), value.get("text")
        if skill is not None and (not isinstance(skill, str) or skill not in NAMES):
            raise ValueError("模型选择了不存在的接口")
        if not isinstance(arguments, dict):
            raise ValueError("模型接口参数必须是对象")
        if text is not None:
            value["text"] = bounded_speech(text)
        if skill == "say" and "text" in arguments:
            arguments["text"] = bounded_speech(arguments["text"])
        if "plan" in value:
            validate_plan(value["plan"])
        return {key: value[key] for key in ("text", "skill", "arguments", "plan") if value.get(key) is not None}
    raise ValueError("没有找到本次请求的有效 JSON 回复")
