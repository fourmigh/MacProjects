"""AppKit 界面：全屏校准窗口 + 置顶控制面板。"""
from __future__ import annotations

import json
import logging
import os
import shutil
import statistics
import time

import objc
from AppKit import (
    NSApplication,
    NSBackingStoreBuffered,
    NSBezierPath,
    NSButton,
    NSColor,
    NSFont,
    NSFontAttributeName,
    NSForegroundColorAttributeName,
    NSMakePoint,
    NSMakeRect,
    NSScreen,
    NSScreenSaverWindowLevel,
    NSSlider,
    NSString,
    NSTextField,
    NSView,
    NSWindow,
    NSWindowCollectionBehaviorCanJoinAllSpaces,
    NSWindowStyleMaskBorderless,
    NSWindowStyleMaskClosable,
    NSWindowStyleMaskTitled,
    NSWindowStyleMaskUtilityWindow,
)
from Foundation import NSObject, NSTimer

from . import model as M

log = logging.getLogger("eyemouse")

# 校准点（相对屏幕的比例）与各阶段时长
GRID_X = [0.10, 0.30, 0.50, 0.70, 0.90]
GRID_Y = [0.10, 0.38, 0.66, 0.95]   # 最上行靠近菜单栏、最下行靠近/Dock 区域
SETTLE = 0.70
COLLECT = 1.20
EXTEND = 1.50        # 当前点样本不足时最多自动多采集这么久
GAP = 0.20
INTRO = 3.0
BLINK_IGNORE = 0.22  # 校准采集时眨眼/丢脸后继续忽略这么久，避开睁眼恢复帧
MIN_SAMPLES = 8

# 界面调参项：(config 键, 显示名, 单位, 最小, 最大, 步进, 小数位)
TUNING_FIELDS = [
    ("smooth_hz", "平滑 smooth_hz", "Hz", 1.0, 4.0, 0.1, 2),
    ("follow_tau", "跟随 follow_tau", "s", 0.05, 0.30, 0.01, 2),
    ("max_speed", "限速 max_speed", "pt/s", 1000.0, 4000.0, 50.0, 0),
    ("deadzone", "死区 deadzone", "pt", 3.0, 14.0, 0.5, 1),
    ("wake_radius", "唤醒 wake_radius", "pt", 8.0, 34.0, 1.0, 1),
    ("confirm_time", "确认 confirm_time", "s", 0.05, 0.35, 0.01, 2),
    ("blink_threshold", "眨眼 blink_threshold", "", 0.45, 0.90, 0.02, 2),
    ("blink_hold", "眨眼静默 blink_hold", "s", 0.04, 0.50, 0.02, 2),
]


def _fmt_value(value, decimals, unit):
    s = ("%." + str(decimals) + "f") % float(value)
    return (s + " " + unit).strip()


def _text(s, x, y, size=17, color=None, bold=False):
    color = color or NSColor.whiteColor()
    font = NSFont.boldSystemFontOfSize_(size) if bold else NSFont.systemFontOfSize_(size)
    attrs = {NSFontAttributeName: font, NSForegroundColorAttributeName: color}
    NSString.stringWithString_(s).drawAtPoint_withAttributes_(NSMakePoint(x, y), attrs)


def _text_centered(s, cx, y, size=17, color=None, bold=False):
    color = color or NSColor.whiteColor()
    font = NSFont.boldSystemFontOfSize_(size) if bold else NSFont.systemFontOfSize_(size)
    attrs = {NSFontAttributeName: font, NSForegroundColorAttributeName: color}
    st = NSString.stringWithString_(s)
    w = st.sizeWithAttributes_(attrs).width
    st.drawAtPoint_withAttributes_(NSMakePoint(cx - w / 2.0, y), attrs)


class _OverlayWindow(NSWindow):
    def canBecomeKeyWindow(self):
        return True

    def canBecomeMainWindow(self):
        return True


class _FirstMouseButton(NSButton):
    """App 不在前台时，第一次点击也直接触发按钮（默认第一下只激活窗口）。"""

    def acceptsFirstMouse_(self, event):
        return True


class _PanelWindow(NSWindow):
    """面板窗口：获得焦点时也能响应 Esc / P 急停；关闭(红叉)走完整退出流程。"""

    def keyDown_(self, event):
        controller = getattr(self, "controller", None)
        if controller is not None and controller.key_emergency(event.keyCode()):
            return
        objc.super(_PanelWindow, self).keyDown_(event)

    def close(self):
        controller = getattr(self, "controller", None)
        if controller is not None:
            controller.on_quit()
            return
        objc.super(_PanelWindow, self).close()


class _CalibrationView(NSView):
    def initWithController_(self, controller):
        self = objc.super(_CalibrationView, self).init()
        if self is None:
            return None
        self.controller = controller
        return self

    def acceptsFirstResponder(self):
        return True

    def keyDown_(self, event):
        code = event.keyCode()
        if code == 53:  # Esc
            self.controller.cancel()
        elif code == 49:  # 空格
            self.controller.key_space()

    def drawRect_(self, rect):
        NSColor.blackColor().setFill()
        NSBezierPath.fillRect_(self.bounds())
        c = self.controller
        w, h = self.bounds().size.width, self.bounds().size.height
        cx, cy = w / 2.0, h / 2.0

        if c.state == "wait":
            _text_centered("眼球追踪校准", cx, cy + 80, 30, bold=True)
            _text_centered("请坐正，离屏幕约 50–60cm，让光从正面照到脸上", cx, cy + 30, 17)
            _text_centered("接下来屏幕会依次出现 20 个白点，每个点盯住约 2 秒，头尽量别动", cx, cy + 2, 17)
            _text_centered("准备好后按 空格 开始", cx, cy - 60, 22, bold=True)
            _text_centered("按 Esc 取消", cx, 60, 14, NSColor.grayColor())
            return

        if c.state == "intro":
            left = max(0.0, INTRO - (time.monotonic() - c.intro_start))
            _text_centered("请坐正，视线看向屏幕，头部保持不动", cx, cy + 40, 20, bold=True)
            _text_centered("%d" % (int(left) + 1), cx, cy - 40, 48, bold=True)
            _text_centered("按 Esc 取消", cx, 60, 14, NSColor.grayColor())
            return

        if c.state in ("settle", "collect", "gap") and c.current_point is not None:
            px, py = c.local_point(c.current_point)
            r = 13.0
            NSColor.whiteColor().setFill()
            NSBezierPath.bezierPathWithOvalInRect_(NSMakeRect(px - r, py - r, 2 * r, 2 * r)).fill()

            if c.state == "collect":
                frac = min(1.0, max(0.0, (time.monotonic() - c.phase_start) / COLLECT))
                path = NSBezierPath.bezierPath()
                path.appendBezierPathWithArcWithCenter_radius_startAngle_endAngle_(
                    NSMakePoint(px, py), 26.0, 90.0, 90.0 - 360.0 * frac)
                path.setLineWidth_(4.0)
                NSColor.colorWithCalibratedRed_green_blue_alpha_(0.20, 0.85, 0.45, 1.0).set()
                path.stroke()

        done = max(0, c.idx)
        total = len(c.points) if c.points else 20
        _text_centered("看向白点，保持不动  (%d/%d)" % (min(done + 1, total), total), cx, h - 90, 18)
        _text_centered("按 Esc 取消", cx, 50, 14, NSColor.grayColor())


class CalibrationController(NSObject):
    """20 点（5 列 × 4 行）校准状态机。"""

    @objc.python_method
    def setup(self, tracker, save_path, on_done):
        self.tracker = tracker
        self.save_path = save_path
        self.on_done = on_done
        self.state = "idle"
        self.points = []
        self.samples = []
        self.groups = []
        self.idx = -1
        self.current_point = None
        self.phase_start = 0.0
        self.intro_start = 0.0
        self._last_ts = -1
        self.window = None
        self.view = None
        self.timer = None
        self.result = None
        self._current_n = 0
        self._ignore_until = 0.0
        return self

    # ---------- 生命周期 ----------

    @objc.python_method
    def start(self):
        screen = NSScreen.mainScreen()
        frame = screen.frame()
        self.sx, self.sy = frame.origin.x, frame.origin.y
        self.sw, self.sh = frame.size.width, frame.size.height

        self.window = _OverlayWindow.alloc().initWithContentRect_styleMask_backing_defer_(
            frame, NSWindowStyleMaskBorderless, NSBackingStoreBuffered, False)
        self.window.setLevel_(NSScreenSaverWindowLevel)
        self.window.setOpaque_(True)
        self.window.setBackgroundColor_(NSColor.blackColor())
        self.window.setCollectionBehavior_(NSWindowCollectionBehaviorCanJoinAllSpaces)
        self.view = _CalibrationView.alloc().initWithController_(self)
        self.window.setContentView_(self.view)
        self.window.makeKeyAndOrderFront_(None)
        self.window.makeFirstResponder_(self.view)
        NSApplication.sharedApplication().activateIgnoringOtherApps_(True)

        self.points = [(self.sx + fx * self.sw, self.sy + fy * self.sh)
                       for fy in GRID_Y for fx in GRID_X]
        self.samples, self.groups = [], []
        self.idx = -1
        self.state = "wait"
        self.intro_start = 0.0
        self.timer = NSTimer.scheduledTimerWithTimeInterval_target_selector_userInfo_repeats_(
            1.0 / 60.0, self, "tick:", None, True)

    @objc.python_method
    def key_space(self):
        if self.state == "wait":
            self.state = "intro"
            self.intro_start = time.monotonic()

    @objc.python_method
    def _teardown(self):
        if self.timer is not None:
            self.timer.invalidate()
            self.timer = None
        if self.window is not None:
            self.window.orderOut_(None)
            self.window = None
            self.view = None
        self.state = "idle"

    @objc.python_method
    def cancel(self):
        self._teardown()
        if self.on_done:
            self.on_done(None)

    # ---------- 绘制辅助 ----------

    @objc.python_method
    def local_point(self, q):
        """Quartz 坐标（左上原点）→ 视图坐标（左下原点）。"""
        return q[0] - self.sx, self.sh - (q[1] - self.sy)

    # ---------- 状态机 ----------

    def tick_(self, timer):
        now = time.monotonic()

        if self.state == "intro":
            if now - self.intro_start >= INTRO:
                self._advance(now)
        elif self.state == "settle":
            if now - self.phase_start >= SETTLE:
                self.state = "collect"
                self.phase_start = now
        elif self.state == "collect":
            self._collect(now)
            elapsed = now - self.phase_start
            # 当前点样本不够（比如中途眨了下眼）就自动多等一会，最多 EXTEND 秒
            if elapsed >= COLLECT and (self._current_n >= MIN_SAMPLES or elapsed >= COLLECT + EXTEND):
                self.state = "gap"
                self.phase_start = now
        elif self.state == "gap":
            if now - self.phase_start >= GAP:
                self._advance(now)

        if self.view is not None:
            self.view.setNeedsDisplay_(True)

    @objc.python_method
    def _advance(self, now):
        self.idx += 1
        if self.idx >= len(self.points):
            self._finish()
            return
        self.current_point = self.points[self.idx]
        self.state = "settle"
        self.phase_start = now
        self._last_ts = -1
        self._current_n = 0
        self._ignore_until = 0.0

    @objc.python_method
    def _collect(self, now):
        feat = self.tracker.snapshot()
        # 眨眼中或刚眨完/刚丢脸：不采样并延后一小段，等眼睛重新聚焦后再收
        if not feat or feat.get("no_face") or feat.get("blink"):
            self._ignore_until = max(self._ignore_until, now + BLINK_IGNORE)
            return
        if now < self._ignore_until:
            return
        ts = feat.get("ts", 0)
        if ts == self._last_ts:
            return
        self._last_ts = ts
        self.samples.append(dict(feat))
        self.groups.append(self.idx)
        self._current_n = getattr(self, "_current_n", 0) + 1

    # ---------- 拟合 ----------

    @objc.python_method
    def _finish(self):
        self._teardown()
        if len(self.samples) < max(80, MIN_SAMPLES * len(self.points) // 2):
            self.result = {"error": "采样太少（%d 个），请检查光线和摄像头" % len(self.samples)}
            log.warning("校准中止: %s", self.result["error"])
            if self.on_done:
                self.on_done(self.result)
            return

        # 逐点检查覆盖：任一点样本不足就中止，绝不写出缺半屏的校准
        counts = []
        for g in range(len(self.points)):
            counts.append(sum(1 for gg in self.groups if gg == g))
        missing = [(g + 1, c) for g, c in enumerate(counts) if c < MIN_SAMPLES]
        if missing:
            desc = "、".join("点%d(%d帧)" % (g, c) for g, c in missing)
            self.result = {"error": "第 %s 样本不足，已保留旧校准，请重新校准" % desc}
            log.warning("校准中止: %s 各点帧数=%s", self.result["error"], counts)
            if self.on_done:
                self.on_done(self.result)
            return
        log.info("校准采样完成: 20点=%s 共%d帧", counts, len(self.samples))

        # 0) 重新校准前先备份旧的 calib.json / last_calibration.json
        raw_path = os.path.join(os.path.dirname(self.save_path), "last_calibration.json")
        for path in (self.save_path, raw_path):
            try:
                if os.path.exists(path):
                    shutil.copy2(path, path + ".bak")
            except Exception as exc:
                log.warning("备份 %s 失败: %s", path, exc)

        # 2) 存一份未清洗的原始样本 + 元数据，之后调模型/特征/个人参数不用再重做校准
        meta = {
            "points": self.points,
            "point_count": len(self.points),
            "screen_w": self.sw,
            "screen_h": self.sh,
            "blink_peaks": (self.tracker.blink_peak_snapshot()
                            if hasattr(self.tracker, "blink_peak_snapshot") else []),
        }
        try:
            with open(raw_path, "w", encoding="utf-8") as f:
                json.dump({"points": self.points, "groups": self.groups,
                           "samples": self.samples, "meta": meta}, f)
        except Exception as exc:
            log.warning("保存 last_calibration.json 失败: %s", exc)

        # 1) 剔除每个点里明显跑偏的帧（走神、眨眼残留/头突然动）
        keep = M.filter_outliers(self.samples, self.groups)
        feats = [self.samples[i] for i in keep]
        groups = [self.groups[i] for i in keep]
        targets = [self.points[g] for g in groups]

        try:
            # 3) 在候选模型（多项式 / RBF / 薄板样条）× 正则强度里选留一误差最小的
            model, errors, spec = M.fit_best(feats, targets, groups)
            # 3b) 按这个人的噪声/眨眼幅度推导个人参数，写进 calib.json 的 personal 块
            personal = M.personalize(model, feats, targets, groups,
                                     self.sw, self.sh, meta["blink_peaks"])
            model.personal = personal
            vals0 = sorted(errors.values())
            median0 = vals0[len(vals0) // 2] if vals0 else float("nan")
            model.quality = {
                "loo_median": round(median0, 1),
                "samples": len(feats),
                "raw_samples": len(self.samples),
                "points": len(self.points),
                "per_point": {str(k + 1): round(v, 1) for k, v in sorted(errors.items())},
            }
            model.save(self.save_path)
        except Exception as exc:
            log.exception("拟合校准模型失败")
            self.result = {"error": "拟合失败: %s（已保留旧校准）" % exc}
            if self.on_done:
                self.on_done(self.result)
            return

        # 4) 在日志里打出每个校准点的特征中位数，方便判断信号质量
        for g in sorted(set(groups)):
            vals = [feats[i] for i, gg in enumerate(groups) if gg == g]
            if not vals:
                continue
            med = {k: statistics.median(v[k] for v in vals) for k in ("gx", "gy", "yaw", "pitch", "scale")}
            px, py = self.points[g]
            log.info("  点%d (%.0f,%.0f) n=%d gx=%.3f gy=%.3f yaw=%.1f pitch=%.1f scale=%.3f",
                     g + 1, px, py, len(vals), med["gx"], med["gy"], med["yaw"], med["pitch"], med["scale"])

        vals = sorted(errors.values())
        median = vals[len(vals) // 2] if vals else float("nan")
        self.result = {
            "model": model,
            "lam": spec.get("lam", 0.0),
            "spec": spec,
            "feature_set": spec.get("label") or getattr(model, "feature_set", ""),
            "per_point": errors,
            "median": median,
            "samples": len(feats),
            "raw_samples": len(self.samples),
            "personal": personal,
        }
        if self.on_done:
            self.on_done(self.result)


class PanelController(NSObject):
    """置顶小面板：暂停 / 调参 / 重新校准 / 关闭摄像头。"""

    @objc.python_method
    def setup(self, on_toggle, on_calibrate, on_quit, on_emergency=None, on_tune=None):
        self.on_toggle = on_toggle
        self.on_calibrate = on_calibrate
        self.on_quit = on_quit
        self.on_emergency = on_emergency
        self.on_tune = on_tune
        self.paused = False
        self.window = None
        self.status = None
        self.detail = None
        return self

    @objc.python_method
    def build(self):
        screen = NSScreen.mainScreen().frame()
        w, h = 430.0, 150.0
        x = screen.origin.x + screen.size.width - w - 24
        y = screen.origin.y + screen.size.height - h - 56
        self.window = _PanelWindow.alloc().initWithContentRect_styleMask_backing_defer_(
            NSMakeRect(x, y, w, h),
            NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskUtilityWindow,
            NSBackingStoreBuffered, False)
        self.window.controller = self
        self.window.setDelegate_(self)
        self.window.setTitle_("EyeMouse")
        self.window.setLevel_(3)  # NSFloatingWindowLevel
        self.window.setReleasedWhenClosed_(False)
        self.window.setHidesOnDeactivate_(False)

        view = self.window.contentView()
        self.status = NSTextField.labelWithString_("初始化中…")
        self.status.setFrame_(NSMakeRect(16, h - 40, w - 32, 22))
        self.status.setFont_(NSFont.boldSystemFontOfSize_(14))
        view.addSubview_(self.status)

        self.detail = NSTextField.labelWithString_("")
        self.detail.setFrame_(NSMakeRect(16, h - 64, w - 32, 20))
        self.detail.setFont_(NSFont.systemFontOfSize_(12))
        self.detail.setTextColor_(NSColor.secondaryLabelColor())
        view.addSubview_(self.detail)

        btn = _FirstMouseButton.buttonWithTitle_target_action_("暂停", self, "toggle:")
        btn.setFrame_(NSMakeRect(16, 20, 84, 32))
        view.addSubview_(btn)
        self.toggle_btn = btn

        btn = _FirstMouseButton.buttonWithTitle_target_action_("调参", self, "tune:")
        btn.setFrame_(NSMakeRect(106, 20, 72, 32))
        view.addSubview_(btn)
        self.tune_btn = btn

        btn = _FirstMouseButton.buttonWithTitle_target_action_("重新校准", self, "calibrate:")
        btn.setFrame_(NSMakeRect(184, 20, 100, 32))
        view.addSubview_(btn)
        self.calibrate_btn = btn

        btn = _FirstMouseButton.buttonWithTitle_target_action_("关闭摄像头", self, "quit:")
        btn.setFrame_(NSMakeRect(290, 20, 116, 32))
        view.addSubview_(btn)
        self.quit_btn = btn

        self.window.makeKeyAndOrderFront_(None)
        NSApplication.sharedApplication().activateIgnoringOtherApps_(True)
        return self.window

    @objc.python_method
    def show(self):
        if self.window is not None:
            self.window.makeKeyAndOrderFront_(None)
            NSApplication.sharedApplication().activateIgnoringOtherApps_(True)

    @objc.python_method
    def set_paused(self, paused):
        self.paused = paused
        if self.toggle_btn is not None:
            self.toggle_btn.setTitle_("继续" if paused else "暂停")

    @objc.python_method
    def set_status(self, text, detail=None):
        if self.status is not None:
            self.status.setStringValue_(text)
        if detail is not None and self.detail is not None:
            self.detail.setStringValue_(detail)

    @objc.python_method
    def key_emergency(self, code):
        """面板有焦点时响应 Esc / P；返回 True 表示已处理（不再往下传）。"""
        name = {53: "esc", 35: "p"}.get(int(code))
        if name is None:
            return False
        if self.on_emergency is not None:
            self.on_emergency(name)
        return True

    def windowShouldClose_(self, sender):
        """点面板红叉：走完整退出流程（停相机 + 结束进程），不再只藏窗口。"""
        self.on_quit()
        return False

    def toggle_(self, sender):
        self.on_toggle()

    def calibrate_(self, sender):
        self.on_calibrate()

    def tune_(self, sender):
        if self.on_tune is not None:
            self.on_tune()

    def quit_(self, sender):
        self.on_quit()


class TuningController(NSObject):
    """调参小窗口：滑块实时改参数并写回 config.json。"""

    @objc.python_method
    def setup(self, on_change, on_restore):
        self.on_change = on_change
        self.on_restore = on_restore
        self.window = None
        self.sliders = {}
        self.value_labels = {}
        self.info_field = None
        return self

    @objc.python_method
    def _build(self):
        screen = NSScreen.mainScreen().frame()
        w, h = 480.0, 520.0
        x = screen.origin.x + screen.size.width - w - 24
        y = max(screen.origin.y + 40, screen.origin.y + screen.size.height - h - 170)
        win = NSWindow.alloc().initWithContentRect_styleMask_backing_defer_(
            NSMakeRect(x, y, w, h),
            NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskUtilityWindow,
            NSBackingStoreBuffered, False)
        win.setTitle_("EyeMouse 调参")
        win.setLevel_(3)
        win.setReleasedWhenClosed_(False)
        win.setHidesOnDeactivate_(False)
        view = win.contentView()

        self.info_field = NSTextField.labelWithString_("")
        self.info_field.setFrame_(NSMakeRect(16, h - 94, w - 32, 78))
        self.info_field.setFont_(NSFont.systemFontOfSize_(11))
        self.info_field.setTextColor_(NSColor.secondaryLabelColor())
        self.info_field.setUsesSingleLineMode_(False)
        self.info_field.setLineBreakMode_(0)
        try:
            self.info_field.setMaximumNumberOfLines_(0)
        except Exception:
            pass
        view.addSubview_(self.info_field)

        for i, (key, label, unit, lo, hi, step, dec) in enumerate(TUNING_FIELDS):
            block = h - 108.0 - 44.0 * (i + 1)
            lab = NSTextField.labelWithString_(label)
            lab.setFrame_(NSMakeRect(16, block + 18, 172, 18))
            lab.setFont_(NSFont.systemFontOfSize_(12))
            view.addSubview_(lab)

            val = NSTextField.labelWithString_("")
            val.setFrame_(NSMakeRect(w - 116, block + 18, 100, 18))
            val.setFont_(NSFont.monospacedDigitSystemFontOfSize_weight_(11, 0))
            val.setAlignment_(2)  # 右对齐
            view.addSubview_(val)
            self.value_labels[key] = val

            sl = NSSlider.sliderWithValue_minValue_maxValue_target_action_(
                lo, lo, hi, self, "sliderChanged:")
            sl.setFrame_(NSMakeRect(190, block, w - 190 - 126, 22))
            sl.setTag_(i)
            sl.setContinuous_(False)
            sl.setDoubleValue_(lo)
            view.addSubview_(sl)
            self.sliders[key] = sl

        btn = _FirstMouseButton.buttonWithTitle_target_action_("恢复个人参数", self, "restore:")
        btn.setFrame_(NSMakeRect(16, 16, 140, 32))
        view.addSubview_(btn)

        btn = _FirstMouseButton.buttonWithTitle_target_action_("关闭", self, "close:")
        btn.setFrame_(NSMakeRect(w - 116, 16, 100, 32))
        view.addSubview_(btn)

        self.window = win
        return win

    @objc.python_method
    def open(self, values, info_lines):
        if self.window is None:
            self._build()
        self.refresh(values, info_lines)
        self.window.makeKeyAndOrderFront_(None)
        NSApplication.sharedApplication().activateIgnoringOtherApps_(True)

    @objc.python_method
    def hide(self):
        if self.window is not None:
            self.window.orderOut_(None)

    @objc.python_method
    def refresh(self, values, info_lines):
        if self.info_field is not None:
            self.info_field.setStringValue_("\n".join(info_lines))
        for key, label, unit, lo, hi, step, dec in TUNING_FIELDS:
            v = float(values.get(key, lo))
            v = min(max(v, lo), hi)
            sl = self.sliders.get(key)
            if sl is not None:
                sl.setDoubleValue_(v)
            vl = self.value_labels.get(key)
            if vl is not None:
                vl.setStringValue_(_fmt_value(v, dec, unit))

    def sliderChanged_(self, sender):
        idx = int(sender.tag())
        key, label, unit, lo, hi, step, dec = TUNING_FIELDS[idx]
        raw = float(sender.floatValue())
        v = round(round(raw / step) * step, dec)
        v = min(max(v, lo), hi)
        sender.setDoubleValue_(v)
        vl = self.value_labels.get(key)
        if vl is not None:
            vl.setStringValue_(_fmt_value(v, dec, unit))
        if self.on_change is not None:
            self.on_change(key, float(v))

    def restore_(self, sender):
        if self.on_restore is not None:
            self.on_restore()

    def close_(self, sender):
        if self.window is not None:
            self.window.orderOut_(None)
