"""摄像头采集 + MediaPipe Face Landmarker 推理（后台线程）。"""
from __future__ import annotations

import threading
import time
from collections import deque

import cv2
import mediapipe as mp
import numpy as np

from . import landmarks as LM

_BaseOptions = mp.tasks.BaseOptions
_FaceLandmarker = mp.tasks.vision.FaceLandmarker
_FaceLandmarkerOptions = mp.tasks.vision.FaceLandmarkerOptions
_RunningMode = mp.tasks.vision.RunningMode


def ensure_camera_access(timeout=120.0):
    """请求并等待摄像头权限（OpenCV 自己请求后会立刻返回失败，所以要这里等）。

    返回 (是否已授权, 状态文字)。
    """
    try:
        from AVFoundation import AVCaptureDevice, AVMediaTypeVideo
    except Exception as exc:  # pragma: no cover
        return True, "no-avfoundation(%s)" % exc

    status = int(AVCaptureDevice.authorizationStatusForMediaType_(AVMediaTypeVideo))
    names = {0: "notDetermined", 1: "restricted", 2: "denied", 3: "authorized"}
    if status == 3:
        return True, "authorized"
    if status in (1, 2):
        return False, names[status]

    ev = threading.Event()
    res = {}

    def _cb(granted):
        res["ok"] = bool(granted)
        ev.set()

    AVCaptureDevice.requestAccessForMediaType_completionHandler_(AVMediaTypeVideo, _cb)
    ev.wait(timeout)
    if "ok" not in res:
        return False, "timeout(没有点击允许/拒绝)"
    return res["ok"], "prompt:granted" if res["ok"] else "prompt:denied"


class Tracker:
    """后台线程持续读摄像头，把最新一帧的视线特征放在 self.latest。"""

    def __init__(self, model_path, camera=0, width=1280, height=720, keep_frame=False):
        self.model_path = model_path
        self.camera = camera
        self.width = width
        self.height = height
        self.keep_frame = keep_frame

        self.latest = None          # 最新的特征 dict（含 ts / ok 字段）
        self.frame = None           # 最新 BGR 帧（keep_frame=True 时有效）
        self.last_face_ts = 0.0     # 最近一次成功检测到脸的时间
        self._open_base = None      # 眼睛正常张开度基线（自适应）
        self.blink_threshold = 0.65  # blendshape 眨眼阈值（可由个人校准覆盖）
        self.blink_peaks = deque(maxlen=50)  # 最近每次眨眼的 blendshape 峰值
        self._blink_active = False
        self._blink_peak = 0.0
        self.fps = 0.0
        self.error = None
        self._running = False
        self._thread = None
        self._lock = threading.Lock()
        self._cap = None
        self._landmarker = None

    # ---------- 生命周期 ----------

    def open(self):
        ok, status = ensure_camera_access()
        if not ok:
            raise RuntimeError(
                "没有摄像头权限（%s）。请到 系统设置 → 隐私与安全性 → 摄像头 里允许 EyeMouse，然后重新打开。" % status)

        cap = cv2.VideoCapture(self.camera, cv2.CAP_AVFOUNDATION)
        if not cap.isOpened():
            cap.release()
            cap = cv2.VideoCapture(self.camera)
        if not cap.isOpened():
            raise RuntimeError("打不开摄像头（可能没有相机权限，或被其它程序占用）")
        cap.set(cv2.CAP_PROP_FRAME_WIDTH, self.width)
        cap.set(cv2.CAP_PROP_FRAME_HEIGHT, self.height)
        cap.set(cv2.CAP_PROP_FPS, 30)
        self._cap = cap

        options = _FaceLandmarkerOptions(
            base_options=_BaseOptions(model_asset_path=self.model_path),
            running_mode=_RunningMode.VIDEO,
            num_faces=1,
            output_face_blendshapes=True,
            output_facial_transformation_matrixes=True,
            min_face_detection_confidence=0.5,
            min_face_presence_confidence=0.5,
            min_tracking_confidence=0.5,
        )
        self._landmarker = _FaceLandmarker.create_from_options(options)

        w = int(cap.get(cv2.CAP_PROP_FRAME_WIDTH))
        h = int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT))
        return w, h

    def start(self):
        if self._thread is not None:
            return
        self.open()
        self._running = True
        self._thread = threading.Thread(target=self._loop, name="eye-tracker", daemon=True)
        self._thread.start()

    def stop(self):
        self._running = False
        if self._thread is not None:
            self._thread.join(timeout=2.0)
            self._thread = None
        if self._landmarker is not None:
            try:
                self._landmarker.close()
            except Exception:
                pass
            self._landmarker = None
        if self._cap is not None:
            self._cap.release()
            self._cap = None

    # ---------- 主循环 ----------

    def _loop(self):
        last_t = time.monotonic()
        t0 = time.monotonic()
        frames = 0
        ts = 0
        while self._running:
            ok, frame = self._cap.read()
            if not ok or frame is None:
                time.sleep(0.01)
                continue

            now = time.monotonic()
            ts = max(ts + 1, int(now * 1000))

            rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
            mp_img = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)
            try:
                result = self._landmarker.detect_for_video(mp_img, ts)
            except Exception as exc:  # 推理偶发失败不该弄死整个线程
                self.error = repr(exc)
                continue

            faces = result.face_landmarks or []
            matrix = None
            if result.facial_transformation_matrixes:
                matrix = result.facial_transformation_matrixes[0]
            shapes = None
            if result.face_blendshapes:
                shapes = result.face_blendshapes[0]

            feat = None
            if faces:
                h, w = frame.shape[:2]
                feat = LM.extract(faces[0], matrix, shapes, aspect=float(w) / float(h))
            if feat is not None:
                feat["ts"] = now
                open_ratio = min(feat["open_l"], feat["open_r"])
                blink_score = max(feat["blink_l"], feat["blink_r"])
                # 睁眼基线：只在不是明显眨眼/眯眼时缓慢跟踪；向下看时眼睑会跟着收窄，
                # 基线会慢慢跟着适应，但不会把"向下看"当成闭眼。
                not_closing = blink_score < max(0.35, self.blink_threshold * 0.75)
                if not_closing and open_ratio > 0.06:
                    if self._open_base is None:
                        self._open_base = open_ratio
                    else:
                        self._open_base = 0.995 * self._open_base + 0.005 * open_ratio
                blink = LM.is_blink(feat, self.blink_threshold)
                # 张开度兜底只抓真正接近闭合的帧（向下看屏幕底部时约为基线的 55–70%、
                # 看 Dock 时更低一些），旧阈值 0.70 会把向下看误判成眨眼；0.38 留出余量。
                if self._open_base is not None:
                    open_cut = max(0.08, 0.38 * self._open_base)
                    if open_ratio < open_cut:
                        blink = True
                self._track_blink_episode(blink_score, open_ratio)
                feat["blink"] = blink
                self.last_face_ts = now
            else:
                self._track_blink_episode(0.0, 0.0)
                feat = {"ts": now, "blink": True, "no_face": True}

            with self._lock:
                self.latest = feat
                if self.keep_frame:
                    self.frame = frame

            frames += 1
            if now - last_t > 0.5:
                self.fps = frames / (now - last_t)
                frames = 0
                last_t = now

    # ---------- 眨眼幅度记录 ----------

    def _track_blink_episode(self, blink_score, open_ratio):
        """检测一次眨眼（开始→结束），记下这次眨眼的 blendshape 峰值。

        只把明显闭眼算作眨眼记录，避免向下看时眼睑收窄产生假峰值，
        污染校准期自动推导的 blink_threshold。
        """
        base = self._open_base
        deeply_closed = base is not None and open_ratio < max(0.07, 0.30 * base)
        # 只把真正明显闭眼算作眨眼记录：向下看时 blendshape 分数可到 0.45–0.55，
        # 用 0.60 作下限避免把这些帧记成眨眼峰值、拉低个人阈值。
        cue = blink_score >= 0.60 or deeply_closed
        if cue:
            if not self._blink_active:
                self._blink_active = True
                self._blink_peak = blink_score
            else:
                self._blink_peak = max(self._blink_peak, blink_score)
        elif self._blink_active and blink_score < 0.50:
            self._blink_active = False
            if self._blink_peak >= 0.50:
                with self._lock:
                    self.blink_peaks.append(float(self._blink_peak))
            self._blink_peak = 0.0

    # ---------- 读取 ----------

    def snapshot(self):
        with self._lock:
            return self.latest

    def blink_peak_snapshot(self):
        with self._lock:
            return list(self.blink_peaks)

    def frame_copy(self):
        with self._lock:
            return None if self.frame is None else self.frame.copy()
