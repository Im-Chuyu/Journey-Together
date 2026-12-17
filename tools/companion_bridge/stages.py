"""Per-turn checkpoints shared by the API and browser providers."""
from collections import deque
import hashlib
import json

from .capabilities import NAMES
from .model import READS


def action_trace(receipt):
    """Report operations and game IDs only, never chat, names or raw arguments."""
    result = receipt.get("result") or {}
    if not isinstance(result, dict):
        return ""
    entries = result.get("results") or result.get("steps") or [receipt]
    trace = []
    for step in entries:
        if not isinstance(step, dict) or step.get("skill") not in NAMES:
            continue
        data = step.get("result") or {}
        if not isinstance(data, dict):
            continue
        fields = [step["skill"]]
        for key in ("scope", "recipe", "target_prefab", "action"):
            value = data.get(key)
            if isinstance(value, str) and value.isascii() and len(value) <= 60 and value.isidentifier():
                fields.append(value)
        if step.get("status") == "failed":
            reason = step.get("reason")
            fields.append(reason if isinstance(reason, str) and reason.isascii() and len(reason) <= 60
                          and reason.replace(":", "_").isidentifier() else "failed")
        trace.append("/".join(fields))
    return ",".join(trace[:12])


def _depends(value, ids):
    if isinstance(value, dict):
        return any(_depends(v, ids) for v in value.values())
    if isinstance(value, list):
        return any(_depends(v, ids) for v in value)
    return isinstance(value, str) and value.startswith("$") and value[1:].split(".", 1)[0] in ids


def next_stage(arguments):
    """Keep one ready prefix. Never break a repeat block or a result reference."""
    steps = arguments.get("steps")
    if not isinstance(steps, list) or not 2 <= len(steps) <= 64 or not all(
            isinstance(s, dict) and isinstance(s.get("skill"), str) and "for_each" not in s
            and isinstance(s.get("arguments", {}), dict) for s in steps):
        return arguments, None
    gathered = crafted = False
    for i, step in enumerate(steps):
        skill = step.get("skill")
        if (gathered and skill in ("craft", "cook")) or (crafted and skill == "cook"):
            # Keep dependent chains intact. A reference within the next stage
            # (e.g. handing over the cooked product) does not block a split.
            ids = {str(s.get("id", n)) for n, s in enumerate(steps[:i], 1)}
            if _depends(steps[i:], ids):
                return arguments, None
            deferred = [{"id": s.get("id"), "skill": s.get("skill")} for s in steps[i:]]
            return {**arguments, "steps": steps[:i]}, {"submitted": i, "deferred": deferred}
        args = step.get("arguments") or {}
        if skill in ("pickup", "pickup_many", "work", "work_many") or (
                skill == "move_items" and isinstance(args, dict) and args.get("mode") == "collect"):
            gathered = True
        if skill == "craft":
            crafted = True
    return arguments, None


def _stable(value):
    if isinstance(value, list):
        return [_stable(item) for item in value]
    if isinstance(value, dict):
        return {k: _stable(v) for k, v in value.items() if k not in
                {"observed_at", "action_id", "request_id", "event_id", "revision", "id"}}
    return value


def _moved(skill, status, result):
    if skill in READS:
        return False
    if not isinstance(result, dict):
        return False
    if skill in ("execute_sequence", "collect_materials", "make"):
        return any(_moved(s.get("skill"), s.get("status"), s.get("result") or {})
                   for s in result.get("steps") or [])
    if skill in ("work_many", "pickup_many", "move_items"):
        return bool(result.get("work_units") or result.get("targets") or result.get("count"))
    return (status == "completed" and not result.get("already_prepared") and not result.get("already_equipped")
            or bool(result.get("progress") or result.get("completed_operations")))


def _pages(skill, args, result):
    """Allow genuinely advancing pages, even during a long inventory search."""
    if skill == "query_batch":
        for query, row in zip(args.get("queries") or [], result.get("results") or []):
            yield from _pages(query.get("skill"), query.get("arguments") or {}, row.get("result") or {})
    elif skill == "observe":
        if args.get("offset") and (result.get("entities") or result.get("tiles")):
            yield (args.get("scope"), args.get("filter"), args["offset"])
        if args.get("contents_offset") and any(e.get("contents") for e in result.get("entities") or []):
            yield ("contents", args.get("container"), args["contents_offset"])


class Progress:
    """Detect repeated unchanged outcomes without imposing a length on productive tasks."""
    def __init__(self):
        self.recent = deque(maxlen=12)
        self.repeats = 0
        self.recipes = {}
        self.reads = self.idle = 0
        self.pages = deque(maxlen=128)
        self.blocker = self.last_effect = self.comment = None

    def redirect(self):
        self.reads = self.idle = self.repeats = 0
        self.recent.clear()

    @property
    def action_only(self):
        return self.reads >= 3 or self.idle >= 4 or self.repeats >= 2

    @property
    def finish_only(self):
        return self.idle >= 6 or self.repeats >= 3

    def action_tools(self, allowed):
        # Never force a write, a world operation or combat just to escape a loop.
        return allowed - READS - {"save_game", "rollback_game", "pause_game", "kick_player", "ban_player"}

    def record(self, receipt, arguments=None):
        skill = receipt.get("skill")
        status = receipt.get("status")
        result = receipt.get("result") or {}
        if not isinstance(result, dict):
            result = {}
        args = arguments if arguments is not None else receipt.get("arguments") or {}
        pages = list(_pages(skill, args, result))
        moved = _moved(skill, status, result)
        advancing = any(page not in self.pages for page in pages)
        if moved or advancing:
            self.redirect()
            self.pages.extend(pages)
        if moved:
            self.pages.clear()
            self.blocker = None
            self.last_effect = {"skill": skill, "status": status, **{k: result[k] for k in
                ("recipe", "count", "placed", "targets", "remaining", "completed", "goal") if k in result}}
            # Source handles, counts and station locations may have changed.
            self.recipes.clear()
        elif not advancing:
            self.idle += 1
            self.reads = self.reads + 1 if skill in READS else 0
            # Group IDs and timestamps change even when a query finds nothing new.
            outcome = result if skill in READS else receipt.get("reason") or result
            raw = json.dumps(_stable([args, outcome]), sort_keys=True, ensure_ascii=False)
            fingerprint = (skill, status, hashlib.sha256(raw.encode()).digest())
            self.repeats = self.recent.count(fingerprint) + 1
            self.recent.append(fingerprint)
        if status == "failed" and skill not in READS:
            self.blocker = {"skill": skill, "reason": receipt.get("reason")}
            detail = (result.get("steps") or [{}])[-1]
            if detail.get("skill"):
                self.blocker["step"] = detail["skill"]
            effect = detail.get("result") or result
            if isinstance(effect, dict):
                for key in ("recipe", "missing", "prepared", "materials", "remaining", "position"):
                    if key in effect:
                        self.blocker[key] = effect[key]
                if effect.get("ingredients") and isinstance(effect["ingredients"][0], dict):
                    self.blocker["missing"] = {i["prefab"]: i["missing"] for i in effect["ingredients"]
                                               if i.get("prefab") and i.get("missing")}
        rows = result.get("results") if skill == "query_batch" else [receipt]
        for row in rows or []:
            data = row.get("result") or {}
            if row.get("skill") == "query_recipe" and isinstance(data, dict) and data.get("recipe"):
                self._remember(data)
        if isinstance(result.get("materials"), dict) and result["materials"].get("recipe"):
            self._remember(result["materials"])

    def _remember(self, data):
        key = (data.get("kind"), data["recipe"])
        self.recipes.pop(key, None)
        self.recipes[key] = {k: data[k] for k in (
            "kind", "recipe", "count", "pots", "operations", "mix", "materials_ready",
            "storage_checked", "missing", "unavailable", "next_step", "can_build_technology",
            "requires_placement", "prepared") if k in data}
        if data.get("stations"):
            self.recipes[key]["stations"] = [s.get("handle") for s in data["stations"][:8]]
        if data.get("sources"):
            self.recipes[key]["sources"] = data["sources"][:10]
        if data.get("ingredients"):
            self.recipes[key]["costs"] = [{k: item[k] for k in ("prefab", "required", "missing") if k in item}
                                          for item in data["ingredients"] if isinstance(item, dict)]
        sites = (data.get("placement") or {}).get("sites")
        if sites:
            self.recipes[key]["site"] = sites[0].get("position")
        if len(self.recipes) > 5:
            self.recipes.pop(next(iter(self.recipes)))

    def guidance(self):
        data = {}
        if self.recipes:
            data["recent_recipes"] = list(self.recipes.values())
        if self.blocker:
            data["blocker"] = self.blocker
        if self.last_effect:
            data["last_effect"] = self.last_effect
        if self.comment:
            data["speaker_comment"] = self.comment
        if self.action_only:
            data["warning"] = "已反复查找或遇到相同阻碍。本轮只做有把握的下一步，或直接说明缺少什么。不要用无关动作代替查询。"
        elif self.reads >= 2:
            data["warning"] = "已经连续查询。结合现有信息立刻推进目标，制作优先用 make。"
        return data
