"""DeepSeek native tools over verified HTTPS; no third-party Python packages."""
import copy
import http.client
import json
import math
import re
import socket
import secrets
import threading
import time

from .capabilities import slim_schema
from .diagnostics import LOG
from .model import READS, model_instructions, bounded_speech, context_data, parse_decision, validate_plan, work_chat_prompt
from .personas import instruction
from .speech_language import reply_instruction

MAX_RESPONSE = 2 * 1024 * 1024
CONTEXT_BYTES = 20000
RECEIPT_BYTES = 8000
API_INSTRUCTIONS = """
用 API 原生工具，按 Schema 传参。每次一个动作或至多8个可批查的独立只读调用。接单短话填 _text，plan 填 _plan，两者只放顶层工具参数。聊天或收尾直接输出纯文本，台词去掉标签和代码块，静默用 say(text="",speak=false)。
tool 消息续接原任务。snapshot_update.set 替换同名字段，remove 删除字段，其余沿用。context_compacted 表示从当前快照和执行摘要续接。details_limited 时按需补查。
"""


def packed(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def byte_size(value):
    return len(packed(value).encode("utf-8"))


def compact_receipt(receipt):
    # The game has already paged explicit observations and container results.
    # Preserve their exact handles, offsets and quantities, including batch queries.
    result = {k: v for k, v in receipt.items() if k not in {"event_id", "request_id", "revision"}}
    details = result.get("result")
    if result.get("skill") not in ("execute_sequence", "collect_materials", "make") or not isinstance(details, dict):
        return result
    steps = details.get("steps")
    if not isinstance(steps, list) or len(steps) < 2 or byte_size(result) <= RECEIPT_BYTES:
        return result
    # Retain the final step intact. Earlier effects also travel in execution.
    start = len(steps) - 1
    remaining = RECEIPT_BYTES - byte_size(steps[start])
    while start > 0:
        remaining -= byte_size(steps[start - 1])
        if remaining < 0:
            break
        start -= 1
    if start:
        result["details_limited"] = True
        result["result"] = {**details, "steps": steps[start:], "earlier_steps_omitted": True}
    return result


class ToolArgumentError(ValueError):
    def __init__(self, path, category, description, allowed=None):
        self.path, self.category, self.allowed = path, category, allowed
        message = f"{path}：{description}"
        if allowed is not None:
            message += "；允许字段：" + ("、".join(allowed) or "无")
        super().__init__(message + "。本次工具未执行。")


def field_path(path, key):
    # Field values and arbitrary text must never appear in diagnostics.
    key = key if isinstance(key, str) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,39}", key) else "<unknown>"
    return path + "." + key


def validate(value, schema, path="arguments", references=None):
    """Validate before execution; include structural locations, never values."""
    if references is not None and isinstance(value, str) and value.startswith("$"):
        root = value[1:].split(".", 1)[0]
        if root not in references or not (value == "$each" or re.fullmatch(r"\$\w+(?:\.\w+)+", value, re.ASCII)):
            raise ToolArgumentError(path, "reference", "请引用已完成的前步字段，如 $dig.drop.handle，循环内可用 $each")
        return  # The actual field and its type can only be resolved in the game.
    kind = schema.get("type")
    matches = {"object": isinstance(value, dict), "array": isinstance(value, list),
               "string": isinstance(value, str), "boolean": type(value) is bool,
               "integer": type(value) is int,
               "number": type(value) in (int, float) and math.isfinite(value)}
    if kind is not None and not matches.get(kind, False):
        raise ToolArgumentError(path, "type", "参数类型应为" + kind)
    if "enum" in schema and value not in schema["enum"]:
        raise ToolArgumentError(path, "enum", "参数枚举值不符合Schema")
    if isinstance(value, dict):
        properties = schema.get("properties", {})
        for key in schema.get("required", []):
            if key not in value:
                raise ToolArgumentError(field_path(path, key), "required", "缺少必填字段")
        for key, item in value.items():
            extra = schema.get("additionalProperties", True)
            if key in properties:
                validate(item, properties[key], field_path(path, key), references)
            elif extra is False:
                raise ToolArgumentError(field_path(path, key), "unknown_field", "未知字段", sorted(properties))
            elif isinstance(extra, dict):
                validate(item, extra, path + ".<entry>", references)
    elif isinstance(value, list):
        if not schema.get("minItems", 0) <= len(value) <= schema.get("maxItems", math.inf):
            raise ToolArgumentError(path, "array_length", "列表长度不符合Schema")
        for index, item in enumerate(value, 1):
            validate(item, schema.get("items", {}), f"{path}[{index}]", references)
    elif isinstance(value, str):
        if not schema.get("minLength", 0) <= len(value) <= schema.get("maxLength", math.inf):
            raise ToolArgumentError(path, "string_length", "文字长度不符合Schema")
        if "pattern" in schema and re.search(schema["pattern"], value) is None:
            raise ToolArgumentError(path, "pattern", "文字格式不符合Schema")
    elif type(value) in (int, float):
        if not math.isfinite(value) or value < schema.get("minimum", -math.inf) or value > schema.get("maximum", math.inf):
            raise ToolArgumentError(path, "number_range", "数值超出范围")
        if "exclusiveMinimum" in schema and value <= schema["exclusiveMinimum"]:
            raise ToolArgumentError(path, "number_range", "数值超出范围")


def validate_options(name, args, path):
    """Check mutually exclusive selectors before queuing any physical action."""
    if name == "collect_materials" and args.get("kind") == "craft" and ("station" in args or "ingredients" in args):
        raise ToolArgumentError(path, "recipe", "制作取料不传 station 或 ingredients，只有料理取料需要这两个可选字段")
    if name == "work_many" and args.get("action") == "HAMMER" and not args.get("targets"):
        raise ToolArgumentError(path, "target", "拆除必须指定 targets 句柄，单个目标用 work")
    if name == "move_items":
        if args.get("mode") == "deliver" and (not args.get("destination") or "radius" in args):
            raise ToolArgumentError(path, "destination", "deliver 必填 destination 句柄，省略 radius")
        if args.get("mode") == "collect" and "destination" in args:
            raise ToolArgumentError(path, "destination", "collect 只从地面捡到身上，请另一步 deliver")
    elif name == "move_to" and sum(k in args for k in ("position", "destination", "target")) != 1:
        raise ToolArgumentError(path, "destination", "请只指定一个 position、destination 或 target")
    elif name == "query_sites":
        if ("item" in args) == ("recipe" in args):
            raise ToolArgumentError(path, "site", "请指定建筑 recipe 或随身 item，二选一")
        if args.get("exact") is True and ("position" not in args or "layout" in args):
            raise ToolArgumentError(path, "site", "exact=true 需要 position 且不能同时传 layout")
    elif name == "observe":
        scope = args.get("scope", "nearby")
        if isinstance(scope, str) and scope.startswith("$"):
            return
        if "target" in args and set(args) - {"target", "radius"}:
            raise ToolArgumentError(path, "scope", "单个 target 只能搭配 radius")
        if "position" in args and scope != "scene":
            raise ToolArgumentError(path, "scope", "指定 position 需要 scope=scene")
        if "container" in args and scope != "containers":
            raise ToolArgumentError(path, "scope", "指定 container 需要 scope=containers")
        if "contents_offset" in args and ("container" not in args or not args.get("contents")):
            raise ToolArgumentError(path, "scope", "内容续页需要 container 和 contents=true")
        if ("action" in args or "target_type" in args) and scope not in ("nearby", "all", "scene"):
            raise ToolArgumentError(path, "scope", "劳动筛选可省略 scope，或用 nearby、all、scene")


def validate_composition(name, arguments, schemas):
    """Preflight every concrete step before the first one can change the world."""
    sequence = name == "execute_sequence"
    key = "steps" if sequence else "queries"
    allowed = schemas[name]["properties"][key]["items"]["properties"]["skill"]["enum"]
    seen = set()

    def check(step, path, refs):
        skill = step.get("skill")
        if skill not in allowed or skill not in schemas:
            raise ToolArgumentError(path + ".skill", "step_skill", "子步骤缺少可用工具", allowed)
        schema = schemas[skill]
        fields = {k: v for k, v in schema["properties"].items() if k not in {"_text", "_plan"}}
        validate(step.get("arguments", {}), {**schema, "properties": fields}, path + ".arguments", refs)
        validate_options(skill, step.get("arguments", {}), path + ".arguments")

    for i, step in enumerate(arguments[key], 1):
        path = f"{name}.arguments.{key}[{i}]"
        identifier = step.get("id", str(i))
        if sequence and ("steps" in step or "for_each" in step):
            if set(step) != {"id", "for_each", "steps"}:
                raise ToolArgumentError(path, "repeat", "循环块应且只应包含 id、for_each 和 steps")
            templates = step["steps"]
            if len(seen) + len(templates) * len(step["for_each"]) > 64:
                raise ToolArgumentError(path, "repeat", "展开后最多64步，请分批执行")
            refs = seen | {"each"}
            for j, template in enumerate(templates, 1):
                child_path = f"{path}.steps[{j}]"
                check(template, child_path, refs)
                label = template["id"]
                refs.add(label)
                for n in range(1, len(step["for_each"]) + 1):
                    expanded = f"{identifier}_{n}_{label}"
                    if expanded in seen or not re.fullmatch(r"[A-Za-z0-9_]{1,40}", expanded):
                        raise ToolArgumentError(child_path + ".id", "step_id", "展开后的步骤 ID 重复、过长或格式不正确")
                    seen.add(expanded)
        else:
            if identifier in seen or sequence and len(seen) >= 64:
                raise ToolArgumentError(path, "step_id", "步骤 ID 重复或展开后超过64步")
            check(step, path, seen if sequence else None)
            seen.add(identifier)


def native_tools(tools):
    result = []
    for tool in tools:
        function = slim_schema(tool)
        function["parameters"]["properties"].update({
            "_text": {"type": "string", "maxLength": 180},
            # Shared format in the system message; validate_plan enforces it locally.
            "_plan": {"type": "object"}})
        result.append({"type": "function", "function": function})
    return result


def speech(value):
    if value is None:
        return ""
    if isinstance(value, str):
        value = re.sub(r"(?:\\)?</?(?:say|text|speak|response|assistant)\s*>", "", value,
                       flags=re.IGNORECASE).strip()
    return bounded_speech(value)


class DeepSeekAPIAdapter:
    diagnostics_kind = "api"
    supports_work_chat = True

    def __init__(self, config):
        if not config.get("api_key"):
            raise ValueError("请在 AssistantAPI.json（或指定的配置文件）填写 api_key，或设置 DEEPSEEK_API_KEY。")
        self.config = dict(config)
        self.label = "DeepSeek API · " + config["model"]
        self.ambient_enabled = config["ambient_enabled"]
        self.lock = threading.Lock()
        self.cancelled = threading.Event()
        self.connection = None
        self.closed = False
        self.messages = []
        self.last_snapshot = {}
        self.pending = None
        self.request_count = self.prompt_tokens = self.completion_tokens = 0
        self.last_prompt_tokens = self.last_completion_tokens = 0
        self.last_cache_hit = None
        self.turn_id = None

    def _post(self, payload, cancelled):
        body = json.dumps(payload, ensure_ascii=False, allow_nan=False).encode("utf-8")
        for attempt in range(self.config["retries"] + 1):
            connection = http.client.HTTPSConnection("api.deepseek.com", timeout=self.config["timeout_seconds"])
            with self.lock:
                if cancelled.is_set() or self.closed:
                    raise ValueError("request_superseded")
                self.connection = connection
                self.request_count += 1
            retry = False
            try:
                connection.request("POST", "/chat/completions", body, {
                    "Authorization": "Bearer " + self.config["api_key"],
                    "Content-Type": "application/json", "User-Agent": "MyFriendsAssistant/1"})
                response = connection.getresponse()
                if response.status != 200:
                    # Never read, log or display provider error bodies/headers.
                    retry = response.status in {429, 500, 502, 503, 504}
                    message = {400: "API请求被拒绝，请检查模型和配置。", 401: "API Key无效，请检查AssistantAPI.json。",
                               402: "DeepSeek余额不足，请充值后重试。", 403: "DeepSeek拒绝访问，请检查账号权限。",
                               404: "API模型或接口不存在，请检查model。", 429: "DeepSeek请求过多，请稍后重试。"}.get(
                                   response.status, "DeepSeek服务暂不可用，请稍后重试。")
                    raise ValueError(message)
                raw = response.read(MAX_RESPONSE + 1)
                if len(raw) > MAX_RESPONSE:
                    raise ValueError("API回复过大，已停止处理。")
                try:
                    result = json.loads(raw)
                except (ValueError, UnicodeError):
                    raise ValueError("API未返回有效JSON。") from None
                if not isinstance(result, dict):
                    raise ValueError("API回复格式错误。")
                return result
            except (OSError, http.client.HTTPException):
                # Ambiguous network failures are not automatically resubmitted.
                raise ValueError("API连接失败或超时，请检查网络后重试。") from None
            except ValueError:
                if not retry or attempt >= self.config["retries"]:
                    raise
            finally:
                with self.lock:
                    if self.connection is connection:
                        self.connection = None
                connection.close()
            if cancelled.wait(min(2 ** attempt, 4)):
                raise ValueError("request_superseded")
        raise ValueError("API请求失败。")

    def _work_chat(self, context):
        # Keep the outstanding native tool call, reasoning and scene untouched.
        nonce = secrets.token_hex(12)
        with self.lock:
            cancelled = self.cancelled
        payload = {"model": self.config["model"], "stream": False, "max_tokens": 512,
                   "thinking": {"type": "disabled"},
                   "messages": [{"role": "user", "content": work_chat_prompt(context, nonce)}]}
        response = self._post(payload, cancelled)
        self._record_usage(response, cancelled)
        choices = response.get("choices")
        if not choices or choices[0].get("finish_reason") != "stop":
            raise ValueError("工作中的对话未完成")
        message = choices[0].get("message") or {}
        if message.get("role") != "assistant" or message.get("tool_calls"):
            raise ValueError("工作中的对话不能直接调用工具")
        reply = parse_decision(message.get("content"), nonce)
        reply["text"] = speech(reply.get("text"))
        return reply

    def decide(self, context):
        if context.get("input_kind") == "work_chat":
            return self._work_chat(context)
        if context.get("input_kind") == "ambient" and not self.ambient_enabled:
            return {}
        tools = native_tools(context.get("tools", []))
        schemas = {tool["function"]["name"]: tool["function"]["parameters"] for tool in tools}
        receipts = context.get("results", [])
        turn_id = context.get("turn_id")
        with self.lock:
            cancelled = self.cancelled
            if self.closed or cancelled.is_set():
                raise ValueError("request_superseded")
            messages = list(self.messages) if receipts and turn_id == self.turn_id else []
            pending = self.pending if messages else None
            previous_snapshot = self.last_snapshot if messages else {}
        data = context_data(context)
        # API tools carry their schemas; previous receipts are already tool messages.
        data.pop("tools", None)
        data.pop("results", None)
        snapshot = data["snapshot"]
        execution = data.pop("execution")
        latest = compact_receipt(receipts[-1]) if receipts else None
        if pending:
            if not receipts or receipts[-1].get("skill") != pending["function"]["name"]:
                raise ValueError("API工具回执与当前任务不一致，已停止。")
            update = {key: value for key, value in data.items()
                      if key not in {"snapshot", "utterance", "original_request", "history", "last_task"}}
            update["snapshot_update"] = {
                "set": {key: value for key, value in snapshot.items() if key not in previous_snapshot or value != previous_snapshot[key]},
                "remove": [key for key in previous_snapshot if key not in snapshot],
            }
            if "parallel" in pending:
                # Map by our query IDs. Never attribute one tool's result to another.
                rows = (latest.get("result") or {}).get("results") or []
                by_id = {row["id"]: row for row in rows if isinstance(row, dict) and "id" in row}
                for index, call in enumerate(pending["parallel"], 1):
                    name = call["function"]["name"]
                    row = by_id.get(str(index))
                    if not row or row.get("skill") != name:
                        row = {"skill": name, "status": "failed", "reason": latest.get("reason") or "missing_query_result"}
                    fields = update if index == len(pending["parallel"]) else {}
                    messages.append({"role": "tool", "tool_call_id": call["id"],
                                     "content": packed({**row, **fields, "details_limited": latest.get("details_limited", False)})})
            else:
                messages.append({"role": "tool", "tool_call_id": pending["id"],
                                 "content": packed({**latest, **update})})
        # The fixed instructions are sent on either path. Budget only the
        # changing messages so a normal tool reply doesn't force a reset.
        omitted = latest and isinstance(latest.get("result"), dict) and latest["result"].get("earlier_steps_omitted")
        if not pending or omitted or context.get("finish_only") or len(messages) >= 10 or byte_size(messages[2:]) > CONTEXT_BYTES:
            messages = [{"role": "system", "content": model_instructions() + "\n" + API_INSTRUCTIONS
                         + "\n当前角色语气：\n" + instruction(snapshot) + "\n" + reply_instruction(context)}]
            data["history"] = [{**entry, **{key: entry[key][:240] for key in ("user", "assistant")
                                           if isinstance(entry.get(key), str)}}
                               for entry in data["history"][-4:]]
            if receipts:
                data["context_compacted"] = True
                data["results"] = [latest]
                data["execution"] = execution
                if len(receipts) > 1 and receipts[-2].get("skill") in {"observe", "query_recipe", "query_sites", "query_batch", "query_actions"}:
                    previous = compact_receipt(receipts[-2])
                    if byte_size(previous) <= 4000:
                        data["results"].insert(0, previous)
                if byte_size({k: v for k, v in data.items() if k != "snapshot"}) > CONTEXT_BYTES:
                    data["execution"] = {**execution, "completed_actions": execution["completed_actions"][-12:],
                                         "limited": True}
                    data["history"] = []
                LOG.info("api_context_rebuilt kept_receipts=%d", len(data["results"]))
            messages.append({"role": "user", "content": packed(data)})
        payload = {"model": self.config["model"], "messages": messages, "stream": False,
                   "max_tokens": self.config["max_tokens"],
                   "thinking": {"type": "enabled" if self.config["thinking"] else "disabled"}}
        if self.config["thinking"]:
            payload["reasoning_effort"] = self.config["reasoning_effort"]
        if tools:
            payload.update(tools=tools, tool_choice="auto")
        # One corrective API round, with no execution of the rejected tool.
        for repair in range(2):
            with self.lock:
                if cancelled.is_set() or self.closed:
                    raise ValueError("request_superseded")
            payload["messages"] = messages
            started = time.monotonic()
            response = self._post(payload, cancelled)
            self._record_usage(response, cancelled)
            try:
                decision, pending, message = self._decision(response, context, schemas)
            except ToolArgumentError as error:
                # Structural metadata only; never log arguments, key, prompt or reasoning.
                LOG.warning("api_tool_rejected category=%s path=%s repair=%d", error.category, error.path, repair)
                if repair:
                    raise
                message = response["choices"][0]["message"]
                messages = messages + [self._saved_message(message), {
                    "role": "tool", "tool_call_id": message["tool_calls"][0]["id"],
                    "content": json.dumps({
                        "status": "failed", "executed": False, "reason": "invalid_tool_arguments", "detail": str(error),
                        "correction": "依据错误位置和本轮 Schema 修正这次尚未执行的调用。保留数量、区域和物品限制，"
                                      "只续接未完成部分。_text/_plan 仅放顶层工具参数。参数仍未知时先做定向查询。",
                    }, ensure_ascii=False)}]
                for call in message["tool_calls"][1:]:
                    messages.append({"role": "tool", "tool_call_id": call["id"],
                                     "content": packed({"status": "failed", "executed": False, "reason": "batch_rejected"})})
                continue
            with self.lock:
                if cancelled.is_set() or self.closed:
                    raise ValueError("request_superseded")
                self.messages = messages + [self._saved_message(message)]
                self.last_snapshot = copy.deepcopy(snapshot)
                self.pending = pending
                self.turn_id = turn_id
            LOG.info("api_response skill=%s elapsed_seconds=%.1f", decision.get("skill", "chat"), time.monotonic() - started)
            return decision

    def _saved_message(self, message):
        # Keep reasoning verbatim for native thinking-mode tool continuation.
        saved = {key: copy.deepcopy(message[key]) for key in ("role", "content", "reasoning_content", "tool_calls") if key in message}
        if self.config["thinking"]:
            saved.setdefault("reasoning_content", "")
        return saved

    def _record_usage(self, response, cancelled):
        usage = response.get("usage") or {}
        with self.lock:
            if cancelled.is_set() or self.closed:
                raise ValueError("request_superseded")
            hit = usage.get("prompt_cache_hit_tokens") if isinstance(usage, dict) else None
            self.last_cache_hit = hit if type(hit) is int and hit >= 0 else None
            for field in ("prompt_tokens", "completion_tokens"):
                value = usage.get(field) if isinstance(usage, dict) else None
                if type(value) is int and value >= 0:
                    setattr(self, field, getattr(self, field) + value)
                    setattr(self, "last_" + field, value)
        if isinstance(usage, dict):
            counts = [usage.get(key) for key in ("prompt_tokens", "completion_tokens",
                                                "prompt_cache_hit_tokens", "prompt_cache_miss_tokens")]
            LOG.info("api_usage input=%s output=%s cache_hit=%s cache_miss=%s",
                     *(value if type(value) is int and value >= 0 else None for value in counts))

    def _decision(self, response, context, schemas):
        choices = response.get("choices")
        if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
            raise ValueError("API未返回模型决定。")
        choice = choices[0]
        if choice.get("finish_reason") not in {"stop", "tool_calls"}:
            raise ValueError("API输出未完成；请检查max_tokens或稍后重试，未执行本次工具。")
        message = choice.get("message")
        if not isinstance(message, dict) or message.get("role") != "assistant":
            raise ValueError("API回复消息格式错误。")
        calls = message.get("tool_calls") or []
        if not isinstance(calls, list):
            raise ValueError("API工具列表格式错误。")
        decision = {}
        pending = None
        if calls:
            if context.get("action_only") and not context.get("finish_only") and len(calls) <= 8 and all(
                    isinstance(c, dict) and isinstance(c.get("id"), str) and c["id"] and c.get("type") == "function"
                    and isinstance(c.get("function"), dict) and c["function"].get("name") in READS for c in calls):
                raise ToolArgumentError("tool_calls", "read_loop", "本次查询未执行。请按现有回执做可行的下一步或说明当前缺口")
            if len(calls) > 1:
                return self._parallel_queries(calls, message, schemas)
            call = calls[0]
            function = call.get("function", {}) if isinstance(call, dict) else {}
            name = function.get("name") if isinstance(function, dict) else None
            if not isinstance(call, dict) or call.get("type") != "function" or name not in schemas or not isinstance(call.get("id"), str) or not call["id"]:
                raise ValueError("API选择了未授权工具。")
            raw = function.get("arguments")
            if not isinstance(raw, str) or len(raw.encode("utf-8")) > 32768:
                raise ValueError("API工具参数过长或格式错误。")
            try:
                arguments = json.loads(raw)
            except ValueError:
                raise ToolArgumentError(name + ".arguments", "json", "工具参数必须是有效的JSON对象") from None
            if isinstance(arguments, dict):
                for key in ("_text", "text") if name == "say" else ("_text",):
                    if isinstance(arguments.get(key), str):
                        arguments[key] = speech(arguments[key])
            validate(arguments, schemas[name], name + ".arguments")
            if name in {"query_batch", "execute_sequence"}:
                validate_composition(name, arguments, schemas)
            plan = arguments.pop("_plan", None)
            if plan is not None:
                try:
                    decision["plan"] = validate_plan(plan)
                except ValueError:
                    raise ToolArgumentError(name + ".arguments._plan", "plan", "任务笔记不符合Schema或长度限制") from None
            text = arguments.pop("_text", None)
            validate_options(name, arguments, name + ".arguments")
            if text:
                decision["text"] = text
            decision.update(skill=name, arguments=arguments)
            pending = copy.deepcopy(call)
        else:
            text = speech(message.get("content"))
            if not text.strip():
                if context.get("input_kind") != "ambient":
                    raise ValueError("API返回了空回答，请重试。")
            else:
                decision["text"] = text
        return decision, pending, message

    def _parallel_queries(self, calls, message, schemas):
        if len(calls) > 8 or "query_batch" not in schemas:
            raise ValueError("本轮只支持最多8个独立查询，未执行。")
        allowed = schemas["query_batch"]["properties"]["queries"]["items"]["properties"]["skill"]["enum"]
        ids = set()
        for call in calls:
            fn = call.get("function") if isinstance(call, dict) else None
            name = fn.get("name") if isinstance(fn, dict) else None
            if (not isinstance(name, str) or name not in schemas or call.get("type") != "function"
                    or not isinstance(call.get("id"), str) or not call["id"] or call["id"] in ids):
                raise ValueError("并列工具未授权或调用编号无效，未执行。")
            ids.add(call["id"])
        queries = []
        decision = {"skill": "query_batch", "arguments": {"queries": queries}}
        for index, call in enumerate(calls, 1):
            fn = call["function"]
            name, raw = fn["name"], fn.get("arguments")
            if name not in allowed:
                raise ToolArgumentError("tool_calls", "mixed_actions", "只允许并列只读查询。动作请改用一次 execute_sequence 或单个工具")
            try:
                args = json.loads(raw) if isinstance(raw, str) else None
            except ValueError:
                args = None
            path = f"tool_calls[{index}].{name}.arguments"
            if isinstance(args, dict):
                args.pop("_text", None)
            validate(args, schemas[name], path)
            validate_options(name, {k: v for k, v in args.items() if k not in {"_text", "_plan"}}, path)
            if "_plan" in args:
                try:
                    decision["plan"] = validate_plan(args.pop("_plan"))
                except ValueError:
                    raise ToolArgumentError(path + "._plan", "plan", "任务笔记格式不正确") from None
            queries.append({"id": str(index), "skill": name, "arguments": args})
        if len(json.dumps(decision["arguments"], ensure_ascii=False).encode()) > 7000:
            raise ToolArgumentError("tool_calls", "size", "本批查询超过7000字节，请拆成更小的批次")
        return decision, {"function": {"name": "query_batch"}, "parallel": calls}, message

    def diagnostics(self):
        with self.lock:
            return {"requests": self.request_count, "prompt_tokens": self.prompt_tokens,
                    "last_cache_hit": self.last_cache_hit,
                    "completion_tokens": self.completion_tokens, "last_prompt_tokens": self.last_prompt_tokens,
                    "last_completion_tokens": self.last_completion_tokens, "pending": self.connection is not None}

    def cancel_pending(self):
        with self.lock:
            self.cancelled.set()
            self.cancelled = threading.Event()
            connection = self.connection
            self.messages, self.pending, self.last_snapshot = [], None, {}
        if connection is not None:
            try:
                if connection.sock is not None:
                    connection.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            connection.close()

    def close(self):
        with self.lock:
            self.closed = True
        self.cancel_pending()
