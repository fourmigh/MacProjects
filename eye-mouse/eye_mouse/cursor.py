"""屏幕几何 + 光标移动 + 固定平滑 + 限速缓动。

控制思路：
  1. 原始预测点先做 3 帧中值，压掉单帧关键点毛刺；
  2. 固定截止频率的一阶低通，手感与速度无关（不再忽快忽慢）；
  3. 光标停住时保持不动，直到平滑后的目标持续偏离停靠点超过 wake_radius
     （滞回）：静止注视的微小漂移不会让光标乱晃；
  4. 一旦唤醒，光标以「距离 / follow_tau」为速度追向目标，并限制最大速度：
     距离远 → 快速滑过去；距离近 → 自动减速，便于看着光标微调；
  5. 追到 deadzone 以内就停稳并记下新的停靠点。
"""
from __future__ import annotations

import math
from collections import deque

import Quartz


def screen_bounds():
    """返回主屏的 Quartz 全局坐标 (x, y, w, h)，原点在左上角。"""
    did = Quartz.CGMainDisplayID()
    b = Quartz.CGDisplayBounds(did)
    return (
        float(b.origin.x),
        float(b.origin.y),
        float(b.size.width),
        float(b.size.height),
    )


def cursor_position():
    ev = Quartz.CGEventCreate(None)
    if ev is None:
        return None
    p = Quartz.CGEventGetLocation(ev)
    return float(p.x), float(p.y)


def warp(x, y):
    """把光标瞬移到 (x, y)。

    实测在 macOS 上不需要"辅助功能"权限（AXIsProcessTrusted 为 false 时也能用）。
    """
    Quartz.CGAssociateMouseAndMouseCursorPosition(True)
    Quartz.CGWarpMouseCursorPosition((x, y))


class CursorMover:
    """把预测出的屏幕坐标变成真实光标位置。"""

    def __init__(self, smooth_hz=2.0, max_speed=2600.0, follow_tau=0.11,
                 deadzone=6.0, wake_radius=16.0, margin=0.0, confirm_time=0.13):
        self.smooth_hz = float(smooth_hz)
        self.max_speed = float(max_speed)
        self.follow_tau = float(follow_tau)
        self.deadzone = float(deadzone)
        self.wake_radius = float(wake_radius)
        self.margin = float(margin)
        self.confirm_time = float(confirm_time)
        self.x0, self.y0, self.w, self.h = screen_bounds()
        self.reset()

    def configure(self, smooth_hz=None, max_speed=None, follow_tau=None,
                  deadzone=None, confirm_time=None, wake_radius=None):
        """更新平滑/移动参数（加载个人校准后调用）。调用方负责 reset。"""
        if smooth_hz is not None:
            self.smooth_hz = float(smooth_hz)
        if max_speed is not None:
            self.max_speed = float(max_speed)
        if follow_tau is not None:
            self.follow_tau = float(follow_tau)
        if deadzone is not None:
            self.deadzone = float(deadzone)
        if confirm_time is not None:
            self.confirm_time = float(confirm_time)
        if wake_radius is not None:
            self.wake_radius = float(wake_radius)

    def reset(self):
        self.last = None
        self.target = None
        self.mode = "idle"
        self._raw = deque(maxlen=3)
        self._fx = None
        self._fy = None
        self._t_prev = None
        self._outside_since = None
        self._anchor = None

    @property
    def filtered(self):
        if self._fx is None:
            return None
        return self._fx, self._fy

    @property
    def locked(self):
        return self.mode == "hold"

    def clamp(self, x, y):
        m = self.margin
        x = min(max(x, self.x0 + m), self.x0 + self.w - 1 - m)
        y = min(max(y, self.y0 + m), self.y0 + self.h - 1 - m)
        return x, y

    @staticmethod
    def _median3(values):
        values = sorted(values)
        return values[len(values) // 2]

    def update(self, x, y, t):
        """输入预测坐标和时间（秒，建议每来一帧相机数据调用一次），返回 (是否移动了, 当前光标坐标)。"""
        if not (math.isfinite(x) and math.isfinite(y)):
            return False, self.last
        x, y = self.clamp(x, y)

        if self._t_prev is None:
            dt = 1.0 / 30.0
        else:
            dt = min(max(t - self._t_prev, 0.004), 0.1)
        self._t_prev = t

        # 1) 3 帧中值：单帧毛刺不会带偏光标
        self._raw.append((x, y))
        mx = self._median3([p[0] for p in self._raw])
        my = self._median3([p[1] for p in self._raw])

        # 2) 固定截止频率低通
        if self._fx is None:
            self._fx, self._fy = mx, my
        else:
            alpha = 1.0 - math.exp(-2.0 * math.pi * self.smooth_hz * dt)
            self._fx += alpha * (mx - self._fx)
            self._fy += alpha * (my - self._fy)

        tx, ty = self.clamp(self._fx, self._fy)
        self.target = (tx, ty)

        # 第一次更新：从当前真实光标位置开始，避免一上来就瞬移
        if self.last is None:
            pos = cursor_position()
            self.last = pos if pos is not None else (tx, ty)

        if self.mode == "idle":
            # 启动后先停住；等目标明显离开当前光标/停靠点才接管
            self.mode = "hold"
            self._anchor = (tx, ty)
            self._outside_since = None
            return False, self.last

        ex, ey = tx - self.last[0], ty - self.last[1]
        dist = math.hypot(ex, ey)

        # 3) 停稳：带滞回，防止静止注视漂移把光标一点点带走
        if self.mode == "hold":
            ax, ay = self._anchor if self._anchor is not None else (tx, ty)
            if math.hypot(tx - ax, ty - ay) <= self.wake_radius:
                self._outside_since = None
                return False, self.last
            if self._outside_since is None:
                self._outside_since = t
                return False, self.last
            if t - self._outside_since < self.confirm_time:
                return False, self.last
            self.mode = "follow"
            self._outside_since = None
            self._anchor = None
            ex, ey = tx - self.last[0], ty - self.last[1]
            dist = math.hypot(ex, ey)

        # 4) 追到死区以内：停下并记住新的停靠点
        if dist <= self.deadzone:
            self.mode = "hold"
            self._anchor = (tx, ty)
            self._outside_since = None
            return False, self.last

        # 5) 限速 + 自动靠近减速
        speed = min(self.max_speed, dist / max(self.follow_tau, 1e-3))
        step = min(dist, speed * dt)
        nx = self.last[0] + ex / dist * step
        ny = self.last[1] + ey / dist * step
        nx, ny = self.clamp(nx, ny)
        if abs(nx - self.last[0]) < 0.05 and abs(ny - self.last[1]) < 0.05:
            return False, self.last
        warp(nx, ny)
        self.last = (nx, ny)
        return True, self.last
