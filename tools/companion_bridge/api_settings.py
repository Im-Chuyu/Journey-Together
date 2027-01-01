"""Desktop editor for the local API configuration; changes apply after restart."""
import tkinter as tk
from tkinter import ttk

from . import api_config

PROVIDERS = {"自动选择": "auto", "DeepSeek API": "deepseek-api", "网页扩展（DeepSeek / 豆包）": "web"}
EFFORTS = {"低（low）": "low", "高（high）": "high", "最高（max）": "max"}


def show(parent, path=None):
    window = tk.Toplevel(parent)
    window.title("大模型设置")
    window.transient(parent)
    window.resizable(False, False)
    try:
        # Do not reveal or accidentally persist an environment-only credential.
        config = api_config.load(path, resolve_env=False)
    except (ValueError, OSError) as error:
        ttk.Label(window, text=str(error), wraplength=480).pack(padx=16, pady=16)
        return window
    body = ttk.Frame(window, padding=16)
    body.pack(fill="both", expand=True)
    body.columnconfigure(1, weight=1)

    def choice(row, name, label, values, current, readonly=True):
        ttk.Label(body, text=label).grid(row=row, column=0, sticky="w", padx=(0, 12), pady=5)
        widget = ttk.Combobox(body, name=name, values=tuple(values), width=32,
                              state="readonly" if readonly else "normal")
        widget.set(current)
        widget.grid(row=row, column=1, sticky="ew", pady=5)
        return widget

    providers = PROVIDERS.copy()
    current = config["provider"]
    if current in ("deepseek-web", "doubao-web"):
        current = "web"
    if current == "demo":
        providers["离线演示"] = "demo"
    provider = choice(0, "provider", "连接方式", providers,
                      next(label for label, value in providers.items() if value == current))
    ttk.Label(body, text="API Key").grid(row=1, column=0, sticky="w", pady=5)
    key = ttk.Entry(body, name="api_key", show="*", width=34)
    key.insert(0, config["api_key"])
    key.grid(row=1, column=1, sticky="ew", pady=5)
    model = choice(2, "model", "模型 ID", ("deepseek-flash", "deepseek-v4-pro"), config["model"], False)
    thinking = tk.BooleanVar(window, value=config["thinking"])
    effort = choice(4, "effort", "思考等级", EFFORTS,
                    next(label for label, value in EFFORTS.items() if value == config["reasoning_effort"]))

    def update_effort():
        effort.configure(state="readonly" if thinking.get() else "disabled")

    ttk.Checkbutton(body, name="thinking", text="启用思考模式", variable=thinking,
                    command=update_effort).grid(row=3, column=1, sticky="w", pady=5)
    update_effort()
    numbers = {}
    for row, name, label, low, high in (
        (5, "max_tokens", "输出上限（含推理）", 512, 32768),
        (6, "timeout_seconds", "网络超时（秒）", 10, 300),
        (7, "retries", "失败重试次数", 0, 2),
    ):
        ttk.Label(body, text=label).grid(row=row, column=0, sticky="w", padx=(0, 12), pady=5)
        variable = tk.StringVar(window, value=str(config[name]))
        ttk.Spinbox(body, name=name, from_=low, to=high, textvariable=variable,
                    width=32).grid(row=row, column=1, sticky="ew", pady=5)
        numbers[name] = variable
    ambient = tk.BooleanVar(window, value=config["ambient_enabled"])
    ttk.Checkbutton(body, name="ambient", text="允许 API 主动闲聊（会产生调用费用）",
                    variable=ambient).grid(row=8, column=0, columnspan=2, sticky="w", pady=5)
    api_fields = [widget for widget in body.grid_slaves() if 1 <= widget.grid_info()["row"] <= 8]
    help_text = ttk.Label(body, wraplength=390)
    help_text.grid(row=9, column=0, columnspan=2, sticky="w", pady=(8, 5))
    hint = ttk.Label(body, name="hint", text="", wraplength=390)
    hint.grid(row=10, column=0, columnspan=2, sticky="w", pady=5)

    def update_provider(event=None):
        mode = providers[provider.get()]
        for widget in api_fields:
            if mode in ("web", "demo"):
                widget.grid_remove()
            else:
                widget.grid()
        help_text.configure(text={
            "auto": "有 Key 时使用 DeepSeek API，否则使用网页扩展。可从环境变量读取 Key。",
            "deepseek-api": "可直接填写模型 ID。Key 留空时读取环境变量 DEEPSEEK_API_KEY。",
            "web": "在浏览器中打开模型网页，用扩展连接当前标签页。模型和思考模式在网页上选择。",
            "demo": "本地演示使用模拟回复。",
        }[mode])
        hint.configure(text="")

    provider.bind("<<ComboboxSelected>>", update_provider)
    update_provider()

    def apply():
        try:
            values = dict(config, provider=providers[provider.get()])
            if values["provider"] in ("auto", "deepseek-api"):
                try:
                    values.update({name: int(variable.get()) for name, variable in numbers.items()})
                except ValueError:
                    raise ValueError("输出上限、超时和重试次数必须填写整数。") from None
                values.update(api_key=key.get().strip(), model=model.get().strip(), thinking=thinking.get(),
                              reasoning_effort=EFFORTS[effort.get()], ambient_enabled=ambient.get())
            api_config.save(values, path)
            config.update(values)
            hint.configure(text="已保存，重启助手后生效。")
        except (ValueError, OSError) as error:
            hint.configure(text=str(error))

    ttk.Button(body, name="save", text="保存", command=apply).grid(row=11, column=0, columnspan=2, pady=8)
    return window
