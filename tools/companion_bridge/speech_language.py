"""Local language preferences, Chinese script conversion and per-message reply hints."""
import ctypes
from functools import lru_cache
import locale
import os
import re


def locale_tag(code):
    code = (code or "").replace("_", "-").lower()
    if code.startswith("zh"):
        return "zh-TW" if code in {"zht", "zh-tw", "zh-hk", "zh-mo"} or "hant" in code else "zh-CN"
    if code.startswith("en"):
        return "en-US"
    if code.startswith("ru"):
        return "ru-RU"
    return None


@lru_cache(maxsize=1)
def system_language():
    if os.name == "nt":
        code = locale.windows_locale.get(ctypes.windll.kernel32.GetUserDefaultUILanguage())
    else:
        code = locale.getlocale()[0]
    return locale_tag(code) or "zh-CN"


def chinese_script(preference):
    for tag in (locale_tag(preference), system_language()):
        if tag in ("zh-CN", "zh-TW"):
            return tag
    return "zh-CN"


HAN = re.compile(r"[\u3400-\u9fff]")


def normalize_chinese(text, preference):
    """Use Windows' local text mapping, without sending audio or installing packages."""
    if os.name != "nt" or not text or not HAN.search(text):
        return text
    tag = chinese_script(preference)
    flag = 0x04000000 if tag == "zh-TW" else 0x02000000
    convert = ctypes.windll.kernel32.LCMapStringEx
    # Ask Windows for the UTF-16 size. Emoji may occupy two code units.
    size = convert(tag, flag, text, -1, None, 0, None, None, 0)
    if size > 0:
        out = ctypes.create_unicode_buffer(size)
        if convert(tag, flag, text, -1, out, size, None, None, 0):
            converted = out.value
            # Windows leaves some ambiguous characters unchanged. Restrict
            # one-to-many conversions to known contexts (里程/公里, 皇后).
            if tag == "zh-CN":
                converted = converted.translate(str.maketrans("後於麽麼裡裏", "后于么么里里"))
                return re.sub("乾(?=[糧粮肉草燥淨净柴湿脆])", "干", converted)
            converted = re.sub("(?<=[這那哪家手箱包袋洞林水屋鍋地心店村營倉子頭面])里(?!程)", "裡", converted)
            converted = re.sub("(?<=[然以之最今隨稍前])后|(?<!皇)后(?=[面來方天邊])", "後", converted)
            return (converted.replace("裏", "裡").replace("制作", "製作").replace("采集", "採集")
                    .replace("頭發", "頭髮").replace("干活", "幹活").replace("面條", "麵條"))
    return text


def message_language(text, preference=None):
    text = text or ""
    han = len(HAN.findall(text))
    latin = re.findall(r"[a-zA-Z]+", text)
    cyrillic = len(re.findall(r"[а-яёА-ЯЁ]", text))
    if cyrillic > max(han, sum(map(len, latin))):
        return "ru-RU"
    if latin and (not han or len(latin) >= 3 and len(latin) > han):
        return "en-US"
    if han:
        return chinese_script(preference)
    return locale_tag(preference) or system_language()


def reply_language(context):
    snapshot = context.get("snapshot") or {}
    text = (context.get("utterance") or "").lstrip(" @")
    for key in ("name", "custom_name", "prefab"):
        name = snapshot.get(key)
        if name and text.casefold().startswith(name.casefold()):
            rest = text[len(name):].lstrip(" ,，!！:：。")
            if rest:
                text = rest
                break
    return message_language(text, snapshot.get("language"))


def reply_instruction(context):
    tag = reply_language(context)
    return {"en-US": "Reply in English throughout this turn, including spoken lines and the final answer.",
            "ru-RU": "Отвечай игроку по-русски, включая реплики и итоговый ответ.",
            "zh-TW": "本輪台詞與最終答覆統一使用繁體中文。",
            "zh-CN": "本轮台词与最终答复统一使用简体中文。"}[tag]
