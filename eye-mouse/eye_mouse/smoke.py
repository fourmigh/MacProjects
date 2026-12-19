"""冒烟测试：只验证「相机能开、脸能找到、虹膜点稳定」，不碰光标。

用法：
    python -m eye_mouse.smoke            # 带预览窗口
    python -m eye_mouse.smoke --no-window
    python -m eye_mouse.smoke --seconds 10
"""
from __future__ import annotations

import argparse
import logging
import os
import sys
import time

import cv2

from . import landmarks as LM
from .tracker import Tracker

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MODEL = os.path.join(ROOT, "models", "face_landmarker.task")

log = logging.getLogger("eyemouse.smoke")


def draw(frame, feat):
    if not feat or feat.get("no_face"):
        cv2.putText(frame, "no face", (20, 40), cv2.FONT_HERSHEY_SIMPLEX, 1.0, (0, 0, 255), 2)
        return frame
    h, w = frame.shape[:2]
    if feat.get("blink"):
        cv2.putText(frame, "blink", (20, 40), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (0, 200, 255), 2)
    txt = "gx=%.3f gy=%.3f yaw=%.1f pitch=%.1f scale=%.3f" % (
        feat["gx"], feat["gy"], feat["yaw"], feat["pitch"], feat["scale"])
    cv2.putText(frame, txt, (20, h - 20), cv2.FONT_HERSHEY_SIMPLEX, 0.55, (0, 255, 0), 1)
    return frame


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-window", action="store_true")
    ap.add_argument("--seconds", type=float, default=0, help="0 表示一直跑")
    args = ap.parse_args(argv)

    if not logging.getLogger().handlers:
        logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s")

    if not os.path.exists(MODEL):
        log.error("找不到模型文件: %s", MODEL)
        return 2

    tracker = Tracker(MODEL, keep_frame=not args.no_window)
    log.info("正在打开摄像头...")
    try:
        w, h = tracker.open()
    except Exception:
        log.exception("打开摄像头失败")
        return 1
    log.info("摄像头: %dx%d", w, h)
    tracker.start()

    t0 = time.monotonic()
    last_report = 0.0
    try:
        while True:
            now = time.monotonic()
            if args.seconds and now - t0 > args.seconds:
                break
            feat = tracker.snapshot()
            if now - last_report >= 1.0:
                last_report = now
                if feat is None:
                    log.info("等待第一帧...")
                elif feat.get("no_face"):
                    log.info("fps=%.1f  没有检测到脸", tracker.fps)
                else:
                    log.info("fps=%.1f  478点OK  gx=%.3f gy=%.3f  iris=(%.3f,%.3f)  yaw=%.1f pitch=%.1f  blink=%s",
                             tracker.fps, feat["gx"], feat["gy"], feat["gx_r"], feat["gy_r"],
                             feat["yaw"], feat["pitch"], feat["blink"])

            if not args.no_window:
                frame = tracker.frame_copy()
                if frame is not None:
                    cv2.imshow("EyeMouse smoke - ESC to quit", draw(frame, feat))
                    if cv2.waitKey(1) & 0xFF == 27:
                        break
            else:
                time.sleep(0.05)
    except KeyboardInterrupt:
        pass
    finally:
        tracker.stop()
        if not args.no_window:
            cv2.destroyAllWindows()
    print("退出。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
