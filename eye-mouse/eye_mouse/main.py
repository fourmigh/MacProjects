"""EyeMouse 主程序：校准 + 实时视线控制光标。

用法：
    python -m eye_mouse.main              # 启动（没有校准会自动进入校准）
    python -m eye_mouse.main --calibrate  # 强制重新校准
    python -m eye_mouse.main --smoke      # 冒烟测试（相机 + 关键点）
"""
from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import time

import Quartz

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODEL_PATH = os.path.join(ROOT, "models", "face_landmarker.task")
SUPPORT = os.path.expanduser("~/Library/Application Support/EyeMouse")
CALIB_PATH = os.path.join(SUPPORT, "calib.json")
CONFIG_PATH = os.path.join(SUPPORT, "config.json")
LOG_PATH = os.path.expanduser("~/Library/Logs/EyeMouse.log")

DEFAULT_CONFIG = {
    "smooth_hz": 2.0,       # 固定低通截止频率（Hz）；越小越稳但延迟越大
    "max_speed": 2600.0,    # 光标最大移动速度（pt/s）
    "follow_tau": 0.11,     # 跟随时间常数（秒）；越大越稳、靠近目标越慢
    "deadzone": 6.0,        # pt，追到离目标这么近就停稳
    "wake_radius": 16.0,    # pt，停稳时目标偏离停靠点超过它才唤醒光标（滞回）
    "confirm_time": 0.13,   # 秒，目标持续离开超过 wake_radius 多久才真正开始移动
    "margin": 0.0,         # 离屏幕边缘的留白
    "camera": 0,
    "width": 1280,
    "height": 720,
    "blink_hold": 0.18,     # 秒，眨眼结束后再静默多久
    "blink_threshold": 0.65,  # blendshape 眨眼阈值（默认由个人校准覆盖）
    # ---- 安全保护 ----
    "manual_override_tol": 3.0,     # pt，光标偏离程序上次写入位置超过它就认定用户在手动控制
    "emergency_corner": True,       # 光标停左上角急停区超过 dwell 秒 → 暂停
    "emergency_corner_size": 12,    # pt
    "emergency_corner_dwell": 0.6,  # 秒
    "emergency_keys": ["esc", "p"], # 键盘急停键（轮询，不拦截按键）
    # ---- 按人自动定参 ----
    "auto_personal": True,          # 用 calib.json 的 personal 块自动设平滑/跟随/眨眼参数
    # ---- 调试 ----
    "debug_log": False,             # true = 每秒把实时特征/预测坐标写进日志
}

# 键盘急停支持的键名 -> macOS 硬件键码（Quartz virtual keycode）
EMERGENCY_KEYCODES = {
    "esc": 53, "escape": 53, "space": 49, "return": 36, "tab": 48,
    "p": 35, "f8": 100, "f9": 101, "f10": 109,
}

# 界面调参里可以手动覆盖个人参数的键（与 ui.TUNING_FIELDS 对应）
TUNING_KEYS = ("smooth_hz", "follow_tau", "max_speed", "deadzone",
               "wake_radius", "confirm_time", "blink_threshold", "blink_hold")

log = logging.getLogger("eyemouse")


def _differs(value, default):
    """数值允许极小浮点误差；其余用 !=。"""
    if (isinstance(value, (int, float)) and not isinstance(value, bool)
            and isinstance(default, (int, float)) and not isinstance(default, bool)):
        return abs(float(value) - float(default)) > 1e-9
    return value != default


def setup_logging():
    os.makedirs(os.path.dirname(LOG_PATH), exist_ok=True)
    handlers = [logging.FileHandler(LOG_PATH, encoding="utf-8")]
    if sys.stdout.isatty():
        handlers.append(logging.StreamHandler(sys.stdout))
    logging.basicConfig(level=logging.INFO, handlers=handlers,
                        format="%(asctime)s %(levelname)s %(message)s")


def load_config():
    """返回 (合并后的配置, config.json 里显式写成非默认值的键)。

    overrides 用来实现优先级：内置默认 < calib.json 的 personal < config.json
    里显式改过的非默认值。旧 config.json 里那批等于默认值的键不会挡住个人参数。
    """
    cfg = dict(DEFAULT_CONFIG)
    file_cfg = {}
    try:
        with open(CONFIG_PATH, encoding="utf-8") as f:
            file_cfg = json.load(f)
        # 只接受当前版本认识的键，旧版遗留键(如 min_cutoff/beta)自动忽略
        for k, v in file_cfg.items():
            if k in DEFAULT_CONFIG:
                cfg[k] = v
        unknown = sorted(set(file_cfg) - set(DEFAULT_CONFIG))
        if unknown:
            log.warning("config.json 里忽略已废弃/未知的键: %s", ", ".join(unknown))
    except FileNotFoundError:
        os.makedirs(SUPPORT, exist_ok=True)
        with open(CONFIG_PATH, "w", encoding="utf-8") as f:
            json.dump(DEFAULT_CONFIG, f, indent=2, ensure_ascii=False)
    except Exception as exc:
        log.warning("读取 config.json 失败，使用默认值: %s", exc)
    overrides = {k: v for k, v in file_cfg.items()
                 if k in DEFAULT_CONFIG and _differs(v, DEFAULT_CONFIG[k])}
    return cfg, overrides


def resolve_params(cfg, overrides, personal):
    """合并三层参数：内置默认 < calib.json 的 personal < config.json 显式非默认值。"""
    p = personal or {}
    auto = bool(cfg.get("auto_personal", True))
    params = {
        "smooth_hz": float(cfg.get("smooth_hz", 2.0)),
        "max_speed": float(cfg.get("max_speed", 2600.0)),
        "follow_tau": float(cfg.get("follow_tau", 0.11)),
        "deadzone": float(cfg.get("deadzone", 6.0)),
        "wake_radius": float(cfg.get("wake_radius", 16.0)),
        "confirm_time": float(cfg.get("confirm_time", 0.13)),
        "blink_threshold": float(cfg.get("blink_threshold", 0.65)),
        "blink_hold": float(cfg.get("blink_hold", 0.18)),
    }
    if auto and p and int(p.get("version", 0)) >= 5:
        for key in ("smooth_hz", "max_speed", "follow_tau", "deadzone",
                    "wake_radius", "confirm_time", "blink_threshold"):
            if p.get(key) is not None:
                params[key] = float(p[key])
    # config.json 里显式写出的非默认值优先（含界面滑块写入的手动覆盖）
    for key in TUNING_KEYS:
        if key in overrides:
            params[key] = float(overrides[key])
    return params


def run_app(force_calibrate=False):
    import objc
    from AppKit import NSApplication, NSBeep
    from Foundation import NSObject, NSTimer

    from . import cursor, ui
    from .model import GazeModel
    from .tracker import Tracker

    cfg, overrides = load_config()

    class AppDelegate(NSObject):
        @objc.python_method
        def setup(self):
            self.cfg = cfg
            self.overrides = overrides
            self.tracker = Tracker(MODEL_PATH, camera=int(cfg["camera"]),
                                   width=int(cfg["width"]), height=int(cfg["height"]))
            self.panel = None
            self.calib = None
            self.model = None
            self.tuning = None
            self.mover = cursor.CursorMover(
                smooth_hz=float(cfg.get("smooth_hz", 2.0)),
                max_speed=float(cfg.get("max_speed", 2600.0)),
                follow_tau=float(cfg.get("follow_tau", 0.11)),
                deadzone=float(cfg.get("deadzone", 6.0)),
                wake_radius=float(cfg.get("wake_radius", 16.0)),
                margin=float(cfg.get("margin", 0.0)),
                confirm_time=float(cfg.get("confirm_time", 0.13)),
            )
            # 键盘急停键（硬件键码）
            self.emergency_keys = []
            for name in cfg.get("emergency_keys") or []:
                key = str(name).strip().lower()
                code = EMERGENCY_KEYCODES.get(key)
                if code is None:
                    log.warning("config.json 里有未知的急停键: %s（支持: %s）",
                                name, ", ".join(sorted(EMERGENCY_KEYCODES)))
                    continue
                self.emergency_keys.append((key, code))
            self.key_prev = {}
            self.params = {}
            # 默认暂停：启动/校准完成后不自动接管光标，等用户点「继续」
            self.paused = True
            self.quitting = False
            self.calibrating = False
            self.last_ts = -1
            self._pred = None
            self.grace_until = 0.0
            self.corner_since = None
            self.blink_until = 0.0
            self.timer = None
            self.last_status = ""
            self._dbg_last = 0.0
            return self

        # ---------- 生命周期 ----------

        def applicationDidFinishLaunching_(self, notification):
            self.tuning = ui.TuningController.alloc().init().setup(
                self.on_tune_change, self.on_tune_restore)
            self.panel = ui.PanelController.alloc().init().setup(
                self.on_toggle, self.on_calibrate, self.on_quit,
                self.on_emergency_key, self.on_open_tuning)
            self.panel.build()
            self.panel.set_paused(True)
            self.tracker.start()
            self.timer = NSTimer.scheduledTimerWithTimeInterval_target_selector_userInfo_repeats_(
                1.0 / 60.0, self, "tick:", None, True)
            if force_calibrate or not os.path.exists(CALIB_PATH):
                self.start_calibration()
            else:
                self.load_model()

        def applicationShouldTerminateAfterLastWindowClosed_(self, sender):
            return False

        def applicationShouldHandleReopen_hasVisibleWindows_(self, sender, hasVisibleWindows):
            """点 Dock 图标（窗口被隐藏/最小化时）重新显示面板。"""
            if not self.calibrating and self.panel is not None and self.panel.window is not None:
                self.panel.show()
            return True

        def applicationWillTerminate_(self, notification):
            self.tracker.stop()

        # ---------- 模型 ----------

        @objc.python_method
        def current_params(self):
            p = getattr(self.model, "personal", None) or {}
            return resolve_params(self.cfg, self.overrides, p)

        @objc.python_method
        def apply_personal(self, verbose=True):
            """把个人参数 + config 覆盖应用到平滑器/移动/眨眼阈值（可实时重配）。"""
            p = getattr(self.model, "personal", None) or {}
            params = self.current_params()
            self.params = params
            self.mover.configure(
                smooth_hz=params["smooth_hz"], max_speed=params["max_speed"],
                follow_tau=params["follow_tau"], deadzone=params["deadzone"],
                wake_radius=params["wake_radius"], confirm_time=params["confirm_time"])
            self.tracker.blink_threshold = params["blink_threshold"]
            if not verbose:
                return
            manual = [k for k in TUNING_KEYS if k in self.overrides]
            manual_txt = (" 手动覆盖=%s" % ",".join(manual)) if manual else ""
            if p and int(p.get("version", 0)) >= 5:
                log.info("个人参数 噪声σx=%.1f σy=%.1f pt | 平滑=%.2fHz 限速=%.0fpt/s "
                         "跟随τ=%.3fs 死区=%.1fpt 唤醒=%.1fpt 确认=%.3fs | 眨眼阈值=%.2f "
                         "眨眼静默=%.2fs(n=%d)%s",
                         p.get("sigma_x", 0), p.get("sigma_y", 0),
                         params["smooth_hz"], params["max_speed"], params["follow_tau"],
                         params["deadzone"], params["wake_radius"], params["confirm_time"],
                         params["blink_threshold"], params["blink_hold"],
                         int(p.get("blink_peaks_n", 0)), manual_txt)
            else:
                if p:
                    log.info("忽略旧版个人参数（version<5）；重新校准后生效")
                log.info("使用默认参数 平滑=%.2fHz 限速=%.0fpt/s 跟随τ=%.3fs 死区=%.1fpt "
                         "唤醒=%.1fpt 确认=%.3fs 眨眼阈值=%.2f 眨眼静默=%.2fs%s",
                         params["smooth_hz"], params["max_speed"], params["follow_tau"],
                         params["deadzone"], params["wake_radius"], params["confirm_time"],
                         params["blink_threshold"], params["blink_hold"], manual_txt)

        # ---------- 界面调参 ----------

        @objc.python_method
        def save_config(self):
            """把当前配置写回 config.json（只写认识的键）。"""
            try:
                data = {k: self.cfg.get(k, v) for k, v in DEFAULT_CONFIG.items()}
                with open(CONFIG_PATH, "w", encoding="utf-8") as f:
                    json.dump(data, f, ensure_ascii=False, indent=2)
            except Exception as exc:
                log.warning("保存 config.json 失败: %s", exc)

        @objc.python_method
        def tuning_values(self):
            return self.current_params()

        @objc.python_method
        def tuning_info_lines(self):
            lines = []
            model = self.model
            if model is not None:
                kind = getattr(model, "kind", "linear")
                fs = getattr(model, "feature_set", "") or ""
                lam = float(getattr(model, "lam", 0.0) or 0.0)
                line = "校准模型: %s %s (lam=%.3g)" % (kind, fs, lam)
                q = getattr(model, "quality", None) or {}
                if q.get("loo_median") is not None:
                    line += " · 留一误差 ±%.1fpt" % float(q["loo_median"])
                if q.get("samples"):
                    line += " · 样本%d/%d · %d点" % (
                        int(q.get("samples", 0)), int(q.get("raw_samples", 0)),
                        int(q.get("points", 0)))
                lines.append(line)
                p = getattr(model, "personal", None) or {}
                if p and int(p.get("version", 0)) >= 5:
                    lines.append("个人噪声: σx=%.1f σy=%.1f pt · 眨眼记录 n=%d" % (
                        float(p.get("sigma_x", 0)), float(p.get("sigma_y", 0)),
                        int(p.get("blink_peaks_n", 0))))
                elif p:
                    lines.append("个人参数是旧版格式，已忽略；重新校准后生效")
            else:
                lines.append("未加载校准模型")
            manual = [k for k in TUNING_KEYS if k in self.overrides]
            if manual:
                lines.append("手动覆盖: " + "、".join(
                    "%s=%g" % (k, float(self.overrides[k])) for k in manual))
            else:
                lines.append("当前全部使用个人参数/默认值；拖动滑块会立即生效并写入 config.json")
            return lines

        @objc.python_method
        def refresh_tuning_ui(self):
            if self.tuning is not None and self.tuning.window is not None:
                self.tuning.refresh(self.tuning_values(), self.tuning_info_lines())

        @objc.python_method
        def on_open_tuning(self):
            if self.calibrating:
                return
            if not self.paused:
                self.pause_with("已暂停（调参）", "调参中 · 关闭窗口后点「继续」恢复")
            self.tuning.open(self.tuning_values(), self.tuning_info_lines())

        @objc.python_method
        def on_tune_change(self, key, value):
            value = float(value)
            self.cfg[key] = value
            if _differs(value, DEFAULT_CONFIG[key]):
                self.overrides[key] = value
            else:
                self.overrides.pop(key, None)
            self.apply_personal(verbose=False)
            self.save_config()
            log.info("界面调参: %s=%.4g%s", key, value,
                     "（手动覆盖）" if key in self.overrides else "（恢复个人/默认）")
            self.refresh_tuning_ui()

        @objc.python_method
        def on_tune_restore(self):
            for key in TUNING_KEYS:
                self.cfg[key] = DEFAULT_CONFIG[key]
                self.overrides.pop(key, None)
            self.apply_personal(verbose=False)
            self.save_config()
            log.info("界面调参: 恢复个人参数（清除手动覆盖）")
            self.refresh_tuning_ui()

        @objc.python_method
        def load_model(self):
            try:
                self.model = GazeModel.load(CALIB_PATH)
                self.apply_personal()
                self.pause_with("已加载校准", "平滑 %.2fHz · 限速 %.0fpt/s · 点「继续」接管" % (
                    self.mover.smooth_hz, self.mover.max_speed))
                log.info("加载校准文件 %s（%s）", CALIB_PATH, getattr(self.model, "feature_set", ""))
            except Exception as exc:
                log.warning("校准文件损坏，重新校准: %s", exc)
                self.start_calibration()

        @objc.python_method
        def start_calibration(self):
            if self.calibrating:
                return
            self.calibrating = True
            if self.tuning is not None:
                self.tuning.hide()
            # 不清空 self.model：校准取消/失败时保留上一份可用校准
            self.mover.reset()
            self._pred = None
            self.panel.set_status("校准中…", "看向白点，保持不动")
            self.panel.window.orderOut_(None)
            log.info("开始校准")
            self.calib = ui.CalibrationController.alloc().init().setup(
                self.tracker, CALIB_PATH, self.on_calibrated)
            self.calib.start()

        @objc.python_method
        def on_calibrated(self, result):
            self.calibrating = False
            self.calib = None
            self.panel.show()
            if not result or "model" not in result:
                msg = (result or {}).get("error", "校准已取消")
                self.paused = True
                self.panel.set_paused(True)
                self.mover.reset()
                self._pred = None
                if self.model is not None:
                    self.panel.set_status("校准失败（保留旧校准）", msg)
                else:
                    self.panel.set_status("未校准", msg)
                log.warning("校准未完成: %s", msg)
                return
            self.model = result["model"]
            self.apply_personal()
            med = result["median"]
            per = ", ".join("%d:%.0f" % (k + 1, v) for k, v in sorted(result["per_point"].items()))
            log.info("校准完成 模型=%s lam=%.3g 样本=%d/%d 留一中位误差=%.1f pt  各点=[%s]",
                     result.get("feature_set", ""), result.get("lam", 0),
                     result["samples"], result.get("raw_samples", result["samples"]), med, per)
            ctrl_txt = "平滑 %.2fHz · 死区 %.1fpt" % (self.mover.smooth_hz, self.mover.deadzone)
            if med > 300:
                self.pause_with("已暂停（误差偏大）",
                                "误差 ±%.0f pt · %s · 建议重校准" % (med, ctrl_txt))
            elif med > 180:
                self.pause_with("已暂停", "误差 ±%.0f pt（偏粗）· %s · 点「继续」" % (med, ctrl_txt))
            else:
                self.pause_with("已暂停", "误差 ±%.0f pt · %s · 点「继续」" % (med, ctrl_txt))
            self.grace_until = time.monotonic() + 0.5
            self.mover.reset()
            self._pred = None

        # ---------- 暂停 / 恢复 ----------

        @objc.python_method
        def pause_with(self, status, detail):
            self.paused = True
            self.panel.set_paused(True)
            self.panel.set_status(status, detail)
            self.mover.reset()
            self._pred = None
            self.last_status = ""

        @objc.python_method
        def auto_yield(self, detail):
            """检测到用户在手动控制光标：立刻交出控制权并保持暂停。"""
            self.paused = True
            self.panel.set_paused(True)
            self.panel.set_status("已暂停（手动接管）", detail)
            self.mover.reset()
            self._pred = None
            self.last_status = ""
            log.info("自动让出控制: %s", detail)

        # ---------- 键盘急停 ----------

        @objc.python_method
        def _trigger_emergency(self, names, source):
            self.pause_with("已暂停（键盘急停）",
                            "按了 %s · 点「继续」恢复" % " / ".join(n.upper() for n in names))
            NSBeep()
            log.info("键盘急停(%s): %s", source, ",".join(names))

        @objc.python_method
        def on_emergency_key(self, name):
            """面板获得焦点时按 Esc / P 的回调。"""
            if self.paused or self.calibrating or self.model is None:
                return
            code = EMERGENCY_KEYCODES.get(name)
            matched = [n for n, c in self.emergency_keys if c == code]
            if not matched:
                return
            self._trigger_emergency(matched[:1], "面板")

        @objc.python_method
        def _poll_emergency_keys(self):
            """轮询硬件按键状态，只在「未按 → 按下」上升沿触发；不拦截按键。"""
            if not self.emergency_keys:
                return
            state = Quartz.kCGEventSourceStateHIDSystemState
            pressed = []
            for name, code in self.emergency_keys:
                down = bool(Quartz.CGEventSourceKeyState(state, code))
                prev = self.key_prev.get(code, False)
                self.key_prev[code] = down
                if down and not prev:
                    pressed.append(name)
            if not pressed:
                return
            if self.paused or self.calibrating or self.model is None:
                return
            self._trigger_emergency(pressed, "轮询")

        # ---------- 按钮回调 ----------

        @objc.python_method
        def on_toggle(self):
            if self.paused:
                self.paused = False
                self.panel.set_paused(False)
                self.mover.reset()
                self._pred = None
                self.last_ts = -1
                self.corner_since = None
                self.blink_until = 0.0
                self.last_status = ""
                self.grace_until = time.monotonic() + 0.4
                self.panel.set_status("追踪中", "视线控制中 · 动一下触控板即可随时夺回")
                log.info("继续：视线接管光标")
            else:
                self.pause_with("已暂停", "点「继续」恢复眼动控制")
                log.info("暂停")

        @objc.python_method
        def on_calibrate(self):
            self.start_calibration()

        @objc.python_method
        def on_quit(self):
            if self.quitting:
                return
            self.quitting = True
            log.info("关闭摄像头并退出")
            self.tracker.stop()
            NSApplication.sharedApplication().terminate_(None)

        # ---------- 主循环 ----------

        def tick_(self, timer):
            now = time.monotonic()
            self._poll_emergency_keys()
            feat = self.tracker.snapshot()
            self._update_status(now, feat)

            if self.paused or self.calibrating or self.model is None or now < self.grace_until:
                return

            # 保护 1：光标不在我们上次写入的位置 → 说明用户在动触控板/鼠标，立刻让出控制
            if self.mover.last is not None:
                pos = cursor.cursor_position()
                if pos is not None:
                    lx, ly = self.mover.last
                    tol = float(self.cfg.get("manual_override_tol", 3.0))
                    if abs(pos[0] - lx) > tol or abs(pos[1] - ly) > tol:
                        self.auto_yield("检测到手动移动光标，已自动交出控制；点「继续」恢复")
                        return

            if feat is None or feat.get("no_face") or feat.get("blink"):
                # 眨眼中：不更新光标，并延后 0.18s 再恢复（等眼睛重新聚焦）
                if feat is not None and feat.get("blink") and not feat.get("no_face"):
                    hold = float(self.params.get(
                        "blink_hold", self.cfg.get("blink_hold", 0.18)))
                    self.blink_until = max(self.blink_until, now + hold)
                # 脸离开画面超过 0.4 秒就重置平滑器，回来时不要拖影
                if now - self.tracker.last_face_ts > 0.4:
                    self.mover.reset()
                    self._pred = None
                return
            if now < self.blink_until:
                return
            ts = feat.get("ts")
            if ts != self.last_ts:
                self.last_ts = ts
                self._pred = self.model.predict(feat)
                if self._pred is not None:
                    self.mover.update(self._pred[0], self._pred[1], now)
            if self.cfg.get("debug_log") and now - self._dbg_last >= 1.0:
                self._dbg_last = now
                filt = self.mover.filtered or self._pred or (0.0, 0.0)
                cur = self.mover.last or (0.0, 0.0)
                log.info("实时 gx=%.3f gy=%.3f 原始=(%+.0f,%+.0f) 平滑=(%+.0f,%+.0f) "
                         "光标=(%+.0f,%+.0f) %s",
                         feat["gx"], feat["gy"], self._pred[0], self._pred[1],
                         filt[0], filt[1], cur[0], cur[1], self.mover.mode)

            # 保护 2：左上角急停区（光标停在角落超过 dwell 秒 → 暂停）
            if self.cfg.get("emergency_corner", True) and self.mover.last is not None:
                size = float(self.cfg.get("emergency_corner_size", 12))
                dwell = float(self.cfg.get("emergency_corner_dwell", 0.6))
                lx, ly = self.mover.last
                if lx <= self.mover.x0 + size and ly <= self.mover.y0 + size:
                    if self.corner_since is None:
                        self.corner_since = now
                    elif now - self.corner_since >= dwell:
                        self.corner_since = None
                        self.pause_with("已暂停（急停）", "光标停在左上角急停区；点「继续」恢复")
                        log.info("急停区触发")
                else:
                    self.corner_since = None

        @objc.python_method
        def _update_status(self, now, feat):
            if self.paused or self.calibrating or self.model is None:
                return
            if feat is None or feat.get("no_face"):
                s = "没有检测到脸"
            elif feat.get("blink"):
                s = "眨眼，暂停移动"
            else:
                s = "追踪中"
            if s != self.last_status:
                self.last_status = s
                self.panel.set_status(s)

    app = NSApplication.sharedApplication()
    delegate = AppDelegate.alloc().init().setup()
    app.setDelegate_(delegate)
    app.setActivationPolicy_(0)  # 普通前台 App（有 Dock 图标，方便 Cmd+Q）
    app.run()


def main(argv=None):
    ap = argparse.ArgumentParser(prog="EyeMouse")
    ap.add_argument("--calibrate", action="store_true", help="启动时强制重新校准")
    ap.add_argument("--smoke", action="store_true", help="冒烟测试")
    ap.add_argument("--no-window", action="store_true", help="配合 --smoke，不开预览窗口")
    ap.add_argument("--seconds", type=float, default=0, help="配合 --smoke 的时长")
    args = ap.parse_args(argv)

    setup_logging()
    if args.smoke:
        from .smoke import main as smoke_main
        smoke_argv = []
        if args.no_window:
            smoke_argv.append("--no-window")
        if args.seconds:
            smoke_argv += ["--seconds", str(args.seconds)]
        return smoke_main(smoke_argv)

    log.info("EyeMouse 启动")
    try:
        run_app(force_calibrate=args.calibrate)
    except Exception:
        log.exception("崩溃")
        raise
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
