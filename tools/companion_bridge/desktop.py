"""Desktop input and speech UI; this program never injects keyboard input into DST."""
import argparse
import json
import os
import queue
import signal
import subprocess
from .paths import data_dir
import threading
import webbrowser
from pathlib import Path

from .adapter import load_adapter
from .capabilities import TOOLS
from .server import BridgeError, Store, make_server
from .voice import WindowsVoice
from .hotkey import VoiceHotkey


def scene_browser(parent, store, copy):
    """Inspect the same observation used for a decision, without a new scan."""
    import tkinter as tk
    from tkinter import ttk
    from .model import SCENE_LABELS

    bar = ttk.Frame(parent)
    bar.pack(fill="x", pady=(2, 8))
    ttk.Label(bar, text="查找").pack(side="left")
    search = tk.StringVar()
    ttk.Entry(bar, textvariable=search, width=24).pack(side="left", padx=8)
    kind = ttk.Combobox(bar, state="readonly", width=12, values=["全部分类", *SCENE_LABELS.values()])
    kind.current(0)
    kind.pack(side="left")
    summary = ttk.Label(parent, foreground="#245c52")
    summary.pack(anchor="w", pady=(0, 6))
    frame = ttk.Frame(parent)
    table = ttk.Treeview(frame, show="headings", height=3, selectmode="browse",
                         columns=("group", "name", "prefab", "count", "distance", "position", "handle"))
    for key, label, width in zip(table["columns"], ("分类", "名称", "物品代码", "数量", "距离", "坐标", "句柄"),
                                 (80, 130, 144, 48, 54, 134, 65)):
        table.heading(key, text=label)
        table.column(key, width=width, minwidth=42, anchor="w")
    scroll = ttk.Scrollbar(frame, command=table.yview)
    table.configure(yscrollcommand=scroll.set)
    scroll.pack(side="right", fill="y")
    table.pack(fill="both", expand=True)
    hint = ttk.Label(parent, text="按距离排列。双击查看实体详情，容器只显示外部信息。")
    hint.pack(anchor="w", side="bottom", pady=(6, 0))
    frame.pack(fill="both", expand=True)
    records = {}
    previous = None

    def selected():
        return records.get(table.focus(), {})

    def details(event):
        item = selected()
        if item:
            show_details(parent, item.get("name") or item.get("prefab") or "实体详情", item)

    table.bind("<Double-1>", details)
    ttk.Button(bar, text="复制句柄", command=lambda: copy(selected()["handle"]) if selected().get("handle") else None).pack(side="right")

    def update(*_, force=False):
        nonlocal previous
        scene = store.decision_scene if store.connected else None
        if not force and scene is previous:
            return
        previous = scene
        table.delete(*table.get_children())
        records.clear()
        if not scene:
            summary.configure(text="等待下一次模型决策。")
            return
        term = search.get().strip().casefold()
        rows = []
        for key, label in SCENE_LABELS.items():
            if kind.current() and kind.get() != label:
                continue
            for item in scene.get(key) or []:
                name, prefab, handle = (item.get(k) or "" for k in ("name", "prefab", "handle"))
                if term and term not in f"{name} {prefab} {handle}".casefold():
                    continue
                pos = item.get("position") or {}
                coords = f"{pos['x']:.1f}, {pos['z']:.1f}" if "x" in pos and "z" in pos else ""
                values = (label, name, prefab, item.get("count", ""), item.get("distance", ""), coords, handle)
                rows.append((item.get("distance", float("inf")), values, item))
        for _, values, item in sorted(rows, key=lambda row: row[0]):
            records[table.insert("", "end", values=values)] = item
        total = scene.get("total", "未知")
        status = f"上次决策   ·   半径 {scene.get('radius', '未知')}   ·   共 {total} 个实体   ·   当前显示 {len(rows)} 个"
        if scene.get("limited") or scene.get("incomplete_details"):
            status += "   ·   部分详情缺失"
        summary.configure(text=status)

    search.trace_add("write", lambda *_: update(force=True))
    kind.bind("<<ComboboxSelected>>", lambda _: update(force=True))
    update(force=True)
    return update


def show_details(parent, title, data):
    import tkinter as tk
    from tkinter.scrolledtext import ScrolledText
    window = tk.Toplevel(parent)
    window.title(title)
    view = ScrolledText(window, width=74, height=28, font=("Consolas", 10), padx=10, pady=10)
    view.pack(fill="both", expand=True)
    view.insert("1.0", json.dumps(data, ensure_ascii=False, indent=2))
    view.config(state="disabled")


def configure_checkmarks(root, style):
    """Give the four options a high-contrast tick independent of the Tk theme."""
    import tkinter as tk

    size = max(15, round(root.winfo_fpixels("12p")))
    icons = []
    for checked in (False, True):
        image = tk.PhotoImage(master=root, width=size, height=size)
        image.put("#176552" if checked else "#78948c", to=(0, 0, size, size))
        if checked:
            # Two joined strokes, scaled with the display's font metrics.
            width = max(2, round(size / 7))
            for x in range(round(size * .15), round(size * .83)):
                y = round(size * .70 - abs(x - size * .39) * (1.12 if x > size * .39 else .92))
                image.put("white", to=(x, y - width // 2, x + 1, y + width))
        else:
            image.put("#ffffff", to=(1, 1, size - 1, size - 1))
        icons.append(image)
    root.option_icons = icons
    style.element_create("Speech.indicator", "image", icons[0], ("selected", icons[1]), sticky="w", width=size + 7)
    style.layout("Speech.TCheckbutton", [("Checkbutton.padding", {"sticky": "nswe", "children": [
        ("Speech.indicator", {"side": "left", "sticky": "w"}),
        ("Checkbutton.focus", {"side": "left", "children": [("Checkbutton.label", {"sticky": "nswe"})]})
    ]})])


def desktop(store, server, language):
    import tkinter as tk
    from tkinter import ttk
    root = tk.Tk()
    root.title("一路同行 · 本机动作与语音助手")
    width = min(860, root.winfo_screenwidth() - 60)
    height = min(660, root.winfo_screenheight() - 100)
    root.geometry(f"{width}x{height}")
    root.configure(bg="#eef2ef")
    root.columnconfigure(0, weight=1)
    # Only the notebook can shrink. The composer always gets its requested height.
    root.rowconfigure(2, weight=1)
    style = ttk.Style(root)
    if "clam" in style.theme_names():
        style.theme_use("clam")
    configure_checkmarks(root, style)
    face = "Microsoft YaHei UI"
    style.configure(".", font=(face, 9), foreground="#223e39", background="#eef2ef")
    style.configure("TButton", padding=(9, 5), borderwidth=1, background="#ffffff", bordercolor="#cdd9d3")
    style.map("TButton", background=[("active", "#deebe6")])
    style.configure("Send.TButton", background="#176552", foreground="white", font=(face, 10, "bold"))
    style.map("Send.TButton", background=[("active", "#125242")])
    style.configure("Stop.TButton", foreground="#974b35")
    style.configure("TNotebook", borderwidth=0)
    style.configure("TNotebook.Tab", padding=(14, 5), background="#e1e9e5")
    style.map("TNotebook.Tab", background=[("selected", "#ffffff")], foreground=[("selected", "#135846")])
    style.configure("Treeview", rowheight=26, fieldbackground="white", background="white")
    style.configure("Treeview.Heading", font=(face, 9, "bold"))
    from .settings import load, save, HOTKEYS
    preferences = load()
    model_config_path = getattr(store, "model_config_path", None)
    voice_hotkey = tk.StringVar(value=preferences.get("voice_hotkey", "F9"))
    hotkey = VoiceHotkey()
    voice = WindowsVoice(language, preferences)
    voice_installing = [False]
    voice_installer = [None]
    speaking = queue.Queue(maxsize=12)
    closed = threading.Event()
    poll_timer = [None]
    speech_epoch = [0]
    header = tk.Frame(root, bg="#183c37", padx=14, pady=9)
    header.grid(row=0, column=0, sticky="ew")
    header.columnconfigure(1, weight=1)
    tk.Label(header, text="一路同行", bg="#183c37", fg="#ffffff", font=(face, 14, "bold")).grid(row=0, column=0)
    connection = tk.Label(header, text="等待游戏配对", anchor="w", width=1, bg="#183c37", fg="#d0ebdf", font=(face, 9))
    connection.grid(row=0, column=1, sticky="ew", padx=14)
    pairing_line = tk.StringVar(value=f"游戏配对码   {store.code}")
    tk.Label(header, textvariable=pairing_line, fg="#f9d496", bg="#183c37",
             font=(face, 9, "bold")).grid(row=0, column=2)
    setup = ttk.Frame(root)
    setup.grid(row=1, column=0, sticky="ew", padx=12, pady=6)
    setup.columnconfigure(0, weight=1)
    mode = getattr(store.adapter, "label", type(store.adapter).__name__)
    ttk.Label(setup, text=mode, width=1, foreground="#46665e").grid(row=0, column=0, sticky="ew")

    def copy(value):
        root.clipboard_clear()
        root.clipboard_append(value)

    tools = ttk.Menubutton(setup, text="连接与工具")
    menu = tk.Menu(tools, tearoff=False)
    menu.add_command(label="复制游戏配对命令", command=lambda: copy(f'c_myfriend_ai("start", "{store.code}")'))
    if hasattr(store.adapter, "secret"):
        menu.add_command(label="复制网页连接码", command=lambda: copy(store.adapter.secret))
        menu.add_command(label="打开 DeepSeek", command=lambda: webbrowser.open("https://chat.deepseek.com/"))
        menu.add_command(label="打开豆包", command=lambda: webbrowser.open("https://www.doubao.com/chat/"))
        extension_folder = Path(__file__).with_name("browser_extension")
        if extension_folder.is_dir():
            menu.add_command(label="打开扩展文件夹", command=lambda: os.startfile(str(extension_folder)))
    if getattr(store.adapter, "diagnostics_kind", None) == "api":
        from .api_config import config_path
        menu.add_command(label="打开 API 配置文件", command=lambda: os.startfile(str(model_config_path or config_path())))
    menu.add_separator()
    menu.add_command(label="打开诊断日志", command=lambda: os.startfile(str(data_dir() / "logs")))
    tools.config(menu=menu)
    tools.grid(row=0, column=1, padx=4)

    def model_settings():
        from .api_settings import show
        show(root, model_config_path)

    ttk.Button(setup, text="大模型设置", width=10, command=model_settings).grid(row=0, column=2, padx=4)
    def pairing_settings():
        window = tk.Toplevel(root); window.title("助手设置")
        ttk.Button(window, text="大模型设置", command=model_settings).pack(anchor="w", padx=12, pady=6)
        ttk.Label(window, text="六位游戏配对码（默认321151，需与模组配置一致）：").pack(anchor="w", padx=12, pady=6)
        game_code = ttk.Entry(window, width=46); game_code.insert(0, store.code); game_code.pack(padx=12)
        ttk.Label(window, text="网页连接码（20～128个ASCII字符，重启后保持不变）：").pack(anchor="w", padx=12, pady=6)
        web_code = ttk.Entry(window, width=46, show="*")
        from .settings import load
        web_code.insert(0, getattr(store.adapter, "secret", "") or load()["web_code"]); web_code.pack(padx=12)
        ttk.Label(window, text="全局语音快捷键（F1～F12）：").pack(anchor="w", padx=12, pady=6)
        key_choice = ttk.Combobox(window, values=HOTKEYS, state="readonly", width=12)
        key_choice.set(voice_hotkey.get()); key_choice.pack(anchor="w", padx=12)
        preferences = load()
        ttk.Label(window, text="识别引擎（离线Whisper需先准备模型）：").pack(anchor="w", padx=12, pady=4)
        asr_choice = ttk.Combobox(window, values=("Whisper 离线识别", "Windows 系统识别"), state="readonly", width=42)
        asr_choice.set("Whisper 离线识别" if preferences.get("asr_backend") == "whisper" else "Windows 系统识别")
        asr_choice.pack(padx=12)
        def install_voice():
            if voice_installing[0]: return
            if listening[0]: hint.config(text="请先停止语音识别再准备运行库。"); return
            voice_installing[0] = True
            hint.config(text="正在安装离线运行库及下载small模型，首次需要联网，请等待。")
            def prepare():
                folder = Path(__file__).parent
                logs = data_dir() / "logs"; logs.mkdir(parents=True, exist_ok=True)
                try:
                    with (logs / "voice-setup.log").open("w", encoding="utf-8") as output:
                        command = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(folder / "setup_voice.ps1")]
                        child = subprocess.Popen(command,
                            stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT, creationflags=subprocess.CREATE_NO_WINDOW)
                        voice_installer[0] = child
                        if closed.is_set():
                            subprocess.run(["taskkill.exe", "/PID", str(child.pid), "/T", "/F"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW, timeout=5)
                        code = child.wait()
                    store.notify("voice_setup", success=code == 0)
                except OSError as error:
                    store.notify("voice_setup", success=False, error=str(error))
                finally: voice_installing[0] = False; voice_installer[0] = None
            threading.Thread(target=prepare, daemon=True).start()
        ttk.Button(window, text="安装/准备离线识别", command=install_voice).pack(anchor="w", padx=12, pady=3)
        ttk.Label(window, text="朗读音色：").pack(anchor="w", padx=12, pady=4)
        voice_choice = ttk.Combobox(window, values=("自动匹配语言",), state="readonly", width=48)
        voice_choice.set(preferences.get("tts_voice") or "自动匹配语言"); voice_choice.pack(padx=12)
        rate = tk.StringVar(value=str(preferences.get("tts_rate", 0)))
        volume = tk.StringVar(value=str(preferences.get("tts_volume", 100)))
        for label, variable, low, high in (("语速（-10～10）：", rate, -10, 10), ("音量（0～100）：", volume, 0, 100)):
            row = ttk.Frame(window); row.pack(fill="x", padx=12, pady=2)
            ttk.Label(row, text=label).pack(side="left")
            ttk.Spinbox(row, from_=low, to=high, textvariable=variable, width=8).pack(side="left")
        def voice_preferences():
            from .settings import validate_voice
            data = {"asr_backend": "whisper" if asr_choice.get().startswith("Whisper") else "windows",
                    "tts_voice": "" if voice_choice.get() == "自动匹配语言" else voice_choice.get(),
                    "tts_rate": int(rate.get()), "tts_volume": int(volume.get())}
            validate_voice(data)
            return data
        def preview():
            try: profile = voice_preferences()
            except ValueError as error: hint.config(text=str(error)); return
            speech_epoch[0] += 1; voice.stop()
            threading.Thread(target=lambda: store.notify("voice_preview", result=voice.run("speak", text="你好，我会陪你一起探索饥荒世界。", options=profile)), daemon=True).start()
        ttk.Button(window, text="试听音色", command=preview).pack(anchor="w", padx=12, pady=4)
        def read_voices():
            result = voice.run("check")
            def update():
                if window.winfo_exists():
                    names = [v["name"] for v in result.get("voices", [])]
                    voice_choice.config(values=["自动匹配语言", *names])
            if not closed.is_set():
                try: root.after(0, update)
                except RuntimeError: pass
        if hasattr(voice, "run"): threading.Thread(target=read_voices, daemon=True).start()
        hint = ttk.Label(window, text="网页码改变后需在扩展重新粘贴一次；游戏码供下次配对使用。", wraplength=420)
        hint.pack(padx=12, pady=8)
        def apply():
            previous = voice_hotkey.get()
            try:
                if listening[0]: raise ValueError("请先停止语音识别，再修改设置。")
                profile = voice_preferences()
                if not bind_hotkey(key_choice.get()):
                    raise ValueError(key_choice.get() + " 已被占用，请选择其他键。")
                store.update_pairing(game_code.get().strip(), web_code.get().strip(), key_choice.get(), voice_preferences=profile)
                voice.configure({**load(), **profile})
                voice_hotkey.set(key_choice.get())
                voice_button.config(text="语音输入 " + voice_hotkey.get())
                pairing_line.set(f"游戏配对码   {store.code}")
                window.destroy()
            except (ValueError, OSError) as error:
                bind_hotkey(previous)
                hint.config(text=str(error))
        ttk.Button(window, text="保存", command=apply).pack(pady=8)
    ttk.Button(setup, text="助手设置", width=9, command=pairing_settings).grid(row=0, column=3)
    composer = ttk.Frame(root)
    composer.grid(row=3, column=0, sticky="ew", padx=12, pady=(6, 8))
    composer.columnconfigure(0, weight=1)
    entry = tk.Text(composer, height=2, width=1, font=(face, 11), padx=9, pady=6, wrap="word",
                    relief="flat", highlightthickness=1, highlightbackground="#becfc7", highlightcolor="#227760")
    entry.grid(row=1, column=0, sticky="ew")
    tabs = ttk.Notebook(root, width=1, height=1)
    tabs.grid(row=2, column=0, sticky="nsew", padx=12)
    chat, scene, activity = (ttk.Frame(tabs, padding=8) for _ in range(3))
    tabs.add(chat, text="对话")
    tabs.add(scene, text="附近现场")
    tabs.add(activity, text="动作记录")
    update_scene = scene_browser(scene, store, copy)
    options = ttk.Frame(composer)
    auto_send, speak = tk.BooleanVar(value=True), tk.BooleanVar(value=False)
    ttk.Checkbutton(options, style="Speech.TCheckbutton", text="识别后自动发送", variable=auto_send).grid(row=0, column=0, sticky="w")
    ttk.Checkbutton(options, style="Speech.TCheckbutton", text="本机念出伙伴回复", variable=speak).grid(row=0, column=1, sticky="w", padx=12)
    broadcast_input = tk.BooleanVar(value=preferences.get("broadcast_input", False))
    whisper_input = tk.BooleanVar(value=preferences.get("whisper_input", False))
    def save_chat_choice():
        try:
            latest = load()
            latest["broadcast_input"] = broadcast_input.get()
            latest["whisper_input"] = whisper_input.get()
            save(latest)
        except (ValueError, OSError) as error:
            broadcast_input.set(preferences.get("broadcast_input", False))
            whisper_input.set(preferences.get("whisper_input", False))
            message.config(text="聊天设置未保存：" + str(error))
        else:
            preferences["broadcast_input"] = broadcast_input.get()
            preferences["whisper_input"] = whisper_input.get()
    ttk.Checkbutton(options, style="Speech.TCheckbutton", text="以玩家身份同步到游戏聊天", variable=broadcast_input,
                    command=save_chat_choice).grid(row=1, column=0, sticky="w")
    ttk.Checkbutton(options, style="Speech.TCheckbutton", text="开启私聊", variable=whisper_input,
                    command=save_chat_choice).grid(row=1, column=1, sticky="w", padx=12)
    buttons = ttk.Frame(composer)
    buttons.grid(row=2, column=0, columnspan=2, sticky="ew", pady=(6, 0))
    message = ttk.Label(composer, text=f"按住 {voice_hotkey.get()} 录音，松开识别。Ctrl + Enter 发送文字。",
                        anchor="w", width=1, foreground="#416356")
    message.grid(row=0, column=0, columnspan=2, sticky="ew", pady=(0, 5))
    usage_line = ttk.Label(root, anchor="w", width=1, foreground="#46665e")
    if getattr(store.adapter, "diagnostics_kind", None) == "api":
        usage_line.grid(row=4, column=0, sticky="ew", padx=12, pady=(0, 6))
    log = tk.Text(chat, height=8, wrap="word", font=("Microsoft YaHei UI", 10), relief="flat",
                  padx=14, pady=10, spacing3=6, state="disabled", background="#fcfbf6")
    chat_scroll = ttk.Scrollbar(chat, command=log.yview)
    chat_scroll.pack(side="right", fill="y")
    log.configure(yscrollcommand=chat_scroll.set)
    log.tag_configure("friend", foreground="#176555")
    log.tag_configure("player", foreground="#243b55")
    log.tag_configure("notice", foreground="#90582e")
    log.pack(fill="both", expand=True)
    manual = ttk.Frame(activity)
    manual.pack(fill="x", pady=(0, 6))
    ttk.Label(activity, text="使用 JSON 参数手动调用。双击记录查看请求或回执。", foreground="#476962").pack(anchor="w")
    events = tk.Listbox(activity, font=("Microsoft YaHei UI", 10), relief="flat", height=6)
    events_scroll = ttk.Scrollbar(activity, command=events.yview)
    events.configure(yscrollcommand=events_scroll.set)
    events_scroll.pack(side="right", fill="y", pady=(6, 0))
    events.pack(fill="both", expand=True, pady=(6, 0))
    history = []

    def inspect_event(event):
        if events.curselection():
            show_details(root, "动作详情", history[events.curselection()[0]])

    events.bind("<Double-1>", inspect_event)

    def record(event):
        from time import strftime
        data = event.get("event") or event
        label = {"call": "请求", "accepted": "已接收", "running": "执行中", "completed": "完成",
                 "failed": "失败", "cancelled": "已取消", "interrupted": "中断", "speech": "语音"}
        status = data.get("status", event["kind"])
        history.append(event)
        events.insert("end", f"  {strftime('%H:%M:%S')}     {label.get(status, status)}     {data.get('skill', '')}     {data.get('reason') or ''}")
        if len(history) > 150:
            history.pop(0)
            events.delete(0)
        events.see("end")

    names = [tool["name"] for tool in TOOLS]
    selected = ttk.Combobox(manual, values=names, width=20, state="readonly")
    selected.set("observe"); selected.pack(side="left")
    arguments = ttk.Entry(manual); arguments.insert(0, '{"scope":"structures","radius":32}')
    arguments.pack(side="left", fill="x", expand=True, padx=6)
    listening = [False]
    continuous = [False]
    listener_stop = threading.Event()
    held_release = threading.Event()
    held_recording = [False]
    voice.on_capture_ready = lambda: store.notify("recognition_ready")

    local_inputs = {}

    def append(text, tag="notice"):
        log.config(state="normal")
        log.insert("end", text + "\n", tag)
        log.see("end")
        if int(log.index("end-1c").split(".")[0]) > 300:
            log.delete("1.0", "50.0")
        log.config(state="disabled")

    def submit():
        text = entry.get("1.0", "end").strip()
        try:
            if not store.is_connected():
                raise BridgeError("游戏未连接：确认模组开启AI大模型模式、六位码一致，并等待自动连接；也可复制手动配对命令。")
            if hasattr(store.adapter, "connection_state"):
                if store.adapter.connection_state() == "disconnected":
                    raise BridgeError("网页尚未连通：刷新当前模型聊天页，在扩展中重新连接，确认弹窗显示网页和助手均已连通。")
            input_id = store.submit(text, broadcast=broadcast_input.get(), whisper=whisper_input.get())
            if input_id:
                local_inputs[input_id] = text
                message.config(text="消息已提交，等待游戏确认。")
            speech_epoch[0] += 1; voice.stop()
            entry.delete("1.0", "end")
        except BridgeError as error:
            message.config(text=str(error))
            append("未发送：" + str(error))

    def listen():
        if listening[0]:
            return
        speech_epoch[0] += 1; voice.stop()
        listening[0] = True; message.config(text="正在识别麦克风输入，请说话…")
        def recognize():
            result = voice.run("recognize")
            if not closed.is_set():
                store.notify("recognition", result=result)
        threading.Thread(target=recognize, daemon=True).start()

    def start_held():
        if listening[0]: return
        speech_epoch[0] += 1; voice.stop()
        held_release.clear(); held_recording[0] = True; listening[0] = True
        message.config(text="正在启动麦克风，请按住快捷键等录音提示。")
        def recognize_held():
            result = voice.listen_held(held_release)
            if not closed.is_set(): store.notify("recognition", result=result)
        threading.Thread(target=recognize_held, daemon=True).start()

    def toggle_continuous():
        if continuous[0]:
            continuous[0] = False; listener_stop.set(); voice.stop_listening()
            continuous_button.config(text="正在停止语音…")
            return
        if listening[0]:
            message.config(text="请等待当前语音识别结束。")
            return
        speech_epoch[0] += 1; voice.stop()
        listening[0], continuous[0] = True, True
        listener_stop.clear()
        continuous_button.config(text="停止持续语音")
        message.config(text="正在启动持续语音，麦克风就绪后请说话。")
        def recognize_continuously():
            try:
                voice.listen_continuously(lambda result: store.notify("recognition", result=result, continuous=True), listener_stop)
            finally:
                store.notify("listener_stopped")
        threading.Thread(target=recognize_continuously, daemon=True).start()

    def call():
        try:
            store.direct_call(selected.get(), json.loads(arguments.get()))
        except (BridgeError, ValueError) as error:
            message.config(text=str(error))

    def stop():
        try:
            store.stop_action()
        except BridgeError as error:
            message.config(text=str(error))

    def toggle_options():
        if options.winfo_manager():
            options.grid_remove()
        else:
            options.grid(row=3, column=0, columnspan=2, sticky="ew", pady=(4, 0))

    ttk.Button(composer, text="发送文字", command=submit, style="Send.TButton", width=9).grid(
        row=1, column=1, sticky="ns", padx=(8, 0))
    voice_button = ttk.Button(buttons, text="语音输入 " + voice_hotkey.get(), command=listen, width=11)
    voice_button.pack(side="left")
    continuous_button = ttk.Button(buttons, text="开启持续语音", command=toggle_continuous, width=11)
    continuous_button.pack(side="left", padx=6)
    options_button = ttk.Button(buttons, text="发言选项 · 公开", command=toggle_options)
    options_button.pack(side="left")
    ttk.Button(buttons, text="停止当前动作", command=stop, style="Stop.TButton", width=11).pack(side="right")
    ttk.Button(manual, text="调用动作", command=call).pack(side="left")

    def send_shortcut(_):
        submit()
        return "break"

    entry.bind("<Control-Return>", send_shortcut)
    entry.focus_set()

    # Let the native font metrics (including Windows scaling) set the floor.
    # Reserve enough space for the optional checkboxes and a usable notebook.
    options.grid(row=3, column=0, columnspan=2, sticky="ew", pady=(4, 0))
    root.update_idletasks()
    minimum_width = max(680, buttons.winfo_reqwidth() + 34, options.winfo_reqwidth() + 24)
    chrome_height = header.winfo_reqheight() + setup.winfo_reqheight() + composer.winfo_reqheight() + 28
    if usage_line.winfo_manager():
        chrome_height += usage_line.winfo_reqheight() + 6
    root.minsize(min(width, minimum_width), min(height, max(460, chrome_height + 125)))
    options.grid_remove()

    def speech_worker():
        while not closed.is_set():
            try:
                epoch, action_id, text = speaking.get(timeout=.3)
            except queue.Empty:
                continue
            if epoch != speech_epoch[0]:
                continue
            store.speech(action_id, "playing")
            result = voice.run("speak", text=text)
            store.speech(action_id, "completed" if result.get("status") == "completed" else "failed")
    threading.Thread(target=speech_worker, daemon=True).start()

    def bind_hotkey(key):
        return hotkey.bind(key)
    if not bind_hotkey(voice_hotkey.get()):
        message.config(text=voice_hotkey.get() + " 注册失败或被占用，请在设置更换或使用语音输入按钮。")

    def poll():
        poll_timer[0] = None
        if closed.is_set(): return
        voice.mod_language = store.snapshot.get("language") if store.connected else None
        for down in hotkey.poll_events():
            if down: start_held()
            elif held_recording[0]:
                held_recording[0] = False; held_release.set()
                message.config(text="录音结束，正在识别…")
        for _ in range(30):
            try:
                event = store.messages.get_nowait()
            except queue.Empty:
                break
            kind = event["kind"]
            if kind == "recognition_ready":
                if held_recording[0]: message.config(text="正在录音，可以说话。松开快捷键后识别。")
            elif kind == "recognition":
                result = event["result"]
                if result.get("status") == "listening":
                    if continuous[0]: message.config(text="持续语音已开启，可以说话。")
                    continue
                if not event.get("continuous"): listening[0] = False; held_recording[0] = False
                elif not continuous[0]: continue
                text = result.get("text", "")
                if text:
                    entry.delete("1.0", "end"); entry.insert("1.0", text)
                    message.config(text="已识别：" + text)
                    if auto_send.get(): submit()
                else: message.config(text=result.get("error", "未识别到语音，请检查麦克风后重试。"))
            elif kind == "listener_stopped":
                listening[0], continuous[0] = False, False
                continuous_button.config(text="开启持续语音")
            elif kind == "voice_setup":
                message.config(text="离线识别已准备好，请在助手设置选择Whisper并保存。" if event.get("success") else "离线识别准备失败，请查看诊断日志中的voice-setup.log后重试。")
            elif kind == "voice_preview":
                message.config(text="试听完成。" if event["result"].get("status") == "completed" else event["result"].get("error", "试听失败"))
            elif kind == "input_rejected":
                reason = {"companion_name_required": "请在消息中包含伙伴名字。", "rate_limited": "消息太快，请稍后再说。",
                          "nearby_chat_other_shard": "伙伴在另一分片，附近私聊无法传达，请关闭私聊后重试。",
                          "invalid_public_text": "游戏聊天消息须为150字符以内的单行文字。",
                          "public_chat_unavailable": "当前游戏无法同步聊天，请检查连接或关闭同步后重试。"}.get(event.get("reason"), "游戏未接收消息，请检查连接。")
                message.config(text=reason)
                local_inputs.pop(event.get("input_id"), None)
                append("未发送：" + event.get("text", "") + "（" + reason + "）")
                if event.get("text") and not entry.get("1.0", "end").strip(): entry.insert("1.0", event["text"])
            elif kind == "input_broadcast_failed":
                append("消息已被游戏接受，但未能确认聊天发送，请查看游戏。")
            elif kind == "assistant":
                append("伙伴：" + event["text"], "friend")
                if speak.get():
                    try:
                        speaking.put_nowait((speech_epoch[0], event.get("action_id"), event["text"]))
                    except queue.Full:
                        store.speech(event.get("action_id"), "failed")
                else: store.speech(event.get("action_id"), "disabled")
            elif kind == "disconnected":
                speech_epoch[0] += 1; voice.stop()
                for text in local_inputs.values():
                    append("未确认：" + text)
                local_inputs.clear()
                append("控制已结束：" + str(event.get("reason")))
            elif kind == "task_replaced":
                speech_epoch[0] += 1; voice.stop()
                append("伙伴已死亡，当前任务停止，仍可聊天。" if event.get("reason") == "companion_dead"
                       else "游戏新指令已接替旧模型任务，连接保持。")
            elif kind == "user":
                text = (event.get("speaker") or "玩家") + "：" + event["text"]
                local_inputs.pop(event.get("input_id"), None)
                append(text, "player")
                message.config(text="游戏已接收消息。")
            elif kind == "error":
                append(event.get("message", "助手异常"))
            elif kind == "planning":
                message.config(text="正在汇总进度和遇到的困难" if event["summary"] else f'伙伴正在决定下一步   ·   第 {event["round"]} 轮')
            elif kind == "work_resumed":
                message.config(text="伙伴正在继续原任务。")
            elif kind in ("call", "result"):
                record(event)
                if kind == "call" and event.get("skill") != "say":
                    skill = event.get("skill")
                    label = {"make": "正在取料、加工或建造", "collect_materials": "正在取料", "query_recipe": "正在核对配方", "query_batch": "正在检查当前条件",
                             "execute_sequence": "正在执行本阶段动作", "craft": "正在制作或建造", "cook": "正在烹饪",
                             "move_items": "正在搬运物资", "transfer": "正在交付", "observe": "正在查看周围",
                             "work_many": "正在工作", "pickup": "正在取物", "move_to": "正在赶路"}
                    message.config(text=label.get(skill, "正在执行 " + str(skill)))
            elif kind == "work_chat":
                message.config(text="伙伴继续工作，正在回复新消息。")
            elif kind == "turn_done":
                message.config(text="本轮对话结束。")
        option_text = "发言选项 · " + ("私聊" if whisper_input.get() else "公开")
        if options_button.cget("text") != option_text:
            options_button.config(text=option_text)
        if tabs.select() == str(scene):
            update_scene()
        status = "游戏已连接" if store.is_connected() else "等待游戏配对"
        if getattr(store.adapter, "diagnostics_kind", None) == "api":
            usage = store.adapter.diagnostics()
            cached = f'，缓存 {usage["last_cache_hit"]}' if usage.get("last_cache_hit") is not None else ""
            usage_text = (f'本次输入 {usage["last_prompt_tokens"]}{cached}，输出 {usage["last_completion_tokens"]}'
                          f'    ·    累计 {usage["requests"]} 次，输入 {usage["prompt_tokens"]}，输出 {usage["completion_tokens"]} tokens')
            if usage_line.cget("text") != usage_text:
                usage_line.config(text=usage_text)
        if hasattr(store.adapter, "connection_state"):
            status += {"connected": " · 模型网页已连接", "background": " · 网页后台等待（仍可发送）",
                       "disconnected": " · 网页暂未连通，请检查浏览器"}[store.adapter.connection_state()]
        if store.busy:
            status += "   ·   正在处理" if not store.current_action else "   ·   正在执行动作"
        if connection.cget("text") != status:
            connection.config(text=status)
        if not closed.is_set(): poll_timer[0] = root.after(100, poll)

    def close():
        if poll_timer[0] is not None:
            root.after_cancel(poll_timer[0]); poll_timer[0] = None
        closed.set(); listener_stop.set(); held_release.set(); voice.close(); store.close()
        installer = voice_installer[0]
        if installer is not None and installer.poll() is None:
            try:
                subprocess.run(["taskkill.exe", "/PID", str(installer.pid), "/T", "/F"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW, timeout=5)
            except (OSError, subprocess.TimeoutExpired): installer.terminate()
        hotkey.close()
        root.destroy()
    root.protocol("WM_DELETE_WINDOW", close)
    poll_timer[0] = root.after(100, poll)
    root.mainloop()


def main():
    from . import api_config
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--headless", action="store_true")
    parser.add_argument("--server", action="store_true", help="Run the assistant without a desktop window for a dedicated server")
    parser.add_argument("--config", type=Path, help="Assistant configuration JSON")
    parser.add_argument("--adapter", help="Explicit local provider adapter .py file")
    parser.add_argument("--provider", choices=api_config.PROVIDERS, default="auto")
    parser.add_argument("--pair-code", help="Override the configured six-digit game pairing code")
    parser.add_argument("--check-config", action="store_true", help="Validate configuration without starting the listener or calling the model")
    parser.add_argument("--speech-language", default="auto")
    parser.add_argument("--voice-check", action="store_true")
    args = parser.parse_args()
    if args.voice_check:
        print(json.dumps(WindowsVoice(args.speech_language).run("check"), ensure_ascii=False)); return
    from .settings import load, save
    if args.pair_code is not None and (len(args.pair_code) != 6 or not args.pair_code.isascii() or not args.pair_code.isdigit()):
        parser.error("pair-code must be six digits")
    try:
        config = api_config.load(args.config, provider=args.provider) if (
            not args.adapter and (args.config is not None or args.provider in ("auto", "deepseek-api"))
        ) else {}
        provider = args.provider
        if args.server and not args.adapter and provider == "auto" and config["provider"] == "auto":
            provider = "deepseek-api"
        preferences = load() if not args.check_config else {"web_code": ""}
        adapter = load_adapter(args.adapter) if args.adapter else api_config.select_adapter(provider, preferences, config)
    except ValueError as error:
        parser.error(str(error))
    if args.check_config:
        close = getattr(adapter, "close", None)
        if callable(close):
            close()
        print("配置有效。", flush=True)
        return
    from .diagnostics import configure
    configure()
    if args.pair_code:
        preferences["pair_code"] = args.pair_code; save(preferences)
    store = Store(adapter, args.pair_code or config.get("pair_code") or preferences["pair_code"])
    store.model_config_path = args.config
    try:
        server = make_server(store)
    except OSError:
        store.close()
        parser.exit(1, "本机端口 18766 已被占用；请检查是否已打开伙伴助手。\n")
    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(f"Loopback assistant: http://127.0.0.1:18766; mode={getattr(store.adapter, 'label', type(store.adapter).__name__)}", flush=True)
    if args.server:
        print("正在等待专服自动配对，请确认游戏启用了 AI 大模型模式和常规配对。", flush=True)
    else:
        print(f'Game console: c_myfriend_ai("start", "{store.code}")', flush=True)
    stop = threading.Event()
    previous_term = signal.signal(signal.SIGTERM, lambda *_: stop.set()) if args.server else None
    try:
        if args.headless or args.server:
            if not args.server:
                print("Local automation client token: " + store.client_token, flush=True)
            stop.wait()
        else:
            desktop(store, server, args.speech_language)
    except KeyboardInterrupt:
        pass
    finally:
        if previous_term is not None:
            signal.signal(signal.SIGTERM, previous_term)
        store.close(); server.shutdown(); server.server_close()


if __name__ == "__main__":
    main()
