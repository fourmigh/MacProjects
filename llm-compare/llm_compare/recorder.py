"""把 LLMCompare 窗口内容录成 H.264 MP4。

只抓取本程序窗口（含展开中的下拉列表与鼠标位置红点），不录系统桌面，
因此不需要 macOS「屏幕录制」权限，也不依赖 ffmpeg。
编码使用系统自带的 AVFoundation / VideoToolbox。
"""
from __future__ import annotations

import ctypes
import os
import threading
import time
from datetime import datetime
from pathlib import Path
from typing import Optional

from PySide6.QtCore import QPoint, QTimer, Qt
from PySide6.QtGui import QColor, QCursor, QImage, QPainter, QPixmap
from PySide6.QtWidgets import QApplication, QWidget

try:
    import AVFoundation as AV
    import CoreMedia
    import Quartz
    from Foundation import NSURL
except Exception as exc:  # pragma: no cover - 仅在缺少 pyobjc 时触发
    AV = None  # type: ignore[assignment]
    _IMPORT_ERROR: Optional[Exception] = exc
else:
    _IMPORT_ERROR = None


class RecorderError(Exception):
    """录像启动/保存失败时抛出，带中文说明。"""


def movies_dir() -> Path:
    return Path.home() / "Movies" / "LLMCompare"


def new_recording_path() -> Path:
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    folder = movies_dir()
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / f"LLMCompare_{stamp}.mp4"
    suffix = 1
    while path.exists():
        path = folder / f"LLMCompare_{stamp}-{suffix}.mp4"
        suffix += 1
    return path


class WindowRecorder:
    """定时抓取 QWidget 画面并用 AVAssetWriter 编码为 mp4。"""

    def __init__(self, widget: QWidget, fps: int = 15) -> None:
        self.widget = widget
        self.fps = max(1, int(fps))
        self._timer = QTimer(widget)
        self._timer.setInterval(int(round(1000.0 / self.fps)))
        self._timer.timeout.connect(self._capture_frame)

        self._recording = False
        self._path: Optional[str] = None
        self._start_monotonic = 0.0
        self._frames = 0

        self._width = 0
        self._height = 0
        self._writer = None
        self._input = None
        self._adaptor = None

    # ------------------------------------------------------------- 公开接口
    @property
    def recording(self) -> bool:
        return self._recording

    @property
    def path(self) -> Optional[str]:
        return self._path

    @property
    def elapsed_s(self) -> float:
        if not self._recording or not self._start_monotonic:
            return 0.0
        return max(0.0, time.monotonic() - self._start_monotonic)

    def start(self, path: Path | str | None = None) -> str:
        if self._recording:
            return self._path or ""
        if _IMPORT_ERROR is not None or AV is None:
            raise RecorderError(
                f"缺少 PyObjC AVFoundation 依赖，无法录像：{_IMPORT_ERROR}"
            )

        target = Path(path) if path is not None else new_recording_path()
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.exists():
            target.unlink()

        # H.264 要求宽高为偶数
        width = max(2, int(self.widget.width()) // 2 * 2)
        height = max(2, int(self.widget.height()) // 2 * 2)

        settings = {
            AV.AVVideoCodecKey: AV.AVVideoCodecTypeH264,
            AV.AVVideoWidthKey: width,
            AV.AVVideoHeightKey: height,
            AV.AVVideoCompressionPropertiesKey: {
                AV.AVVideoAverageBitRateKey: 4_000_000,
                AV.AVVideoMaxKeyFrameIntervalKey: self.fps * 2,
                AV.AVVideoProfileLevelKey: AV.AVVideoProfileLevelH264HighAutoLevel,
            },
        }
        try:
            writer, error = AV.AVAssetWriter.alloc().initWithURL_fileType_error_(
                NSURL.fileURLWithPath_(str(target)), AV.AVFileTypeMPEG4, None
            )
        except Exception as exc:  # noqa: BLE001
            raise RecorderError(f"无法创建视频文件：{exc}") from exc
        if writer is None:
            raise RecorderError(f"无法创建视频文件：{error}")

        video_input = (
            AV.AVAssetWriterInput.assetWriterInputWithMediaType_outputSettings_(
                AV.AVMediaTypeVideo, settings
            )
        )
        video_input.setExpectsMediaDataInRealTime_(True)
        attrs = {
            Quartz.kCVPixelBufferPixelFormatTypeKey: Quartz.kCVPixelFormatType_32BGRA,
            Quartz.kCVPixelBufferWidthKey: width,
            Quartz.kCVPixelBufferHeightKey: height,
        }
        adaptor = (
            AV.AVAssetWriterInputPixelBufferAdaptor
            .assetWriterInputPixelBufferAdaptorWithAssetWriterInput_sourcePixelBufferAttributes_(
                video_input, attrs
            )
        )
        writer.addInput_(video_input)
        if not writer.startWriting():
            err = writer.error()
            raise RecorderError(f"视频编码器启动失败：{err}")
        writer.startSessionAtSourceTime_(CoreMedia.CMTimeMake(0, self.fps))

        self._width = width
        self._height = height
        self._writer = writer
        self._input = video_input
        self._adaptor = adaptor
        self._path = str(target)
        self._frames = 0
        self._start_monotonic = time.monotonic()
        self._recording = True

        # 立即抓一帧，避免停止太快时视频里没有画面
        self._capture_frame()
        self._timer.start()
        return self._path

    def stop(self) -> str:
        if not self._recording:
            return self._path or ""
        self._recording = False
        self._timer.stop()
        path = self._path or ""
        writer = self._writer
        video_input = self._input
        self._writer = None
        self._input = None
        self._adaptor = None
        if writer is None:
            return path
        try:
            if video_input is not None:
                video_input.markAsFinished()
            done = threading.Event()
            writer.finishWritingWithCompletionHandler_(lambda: done.set())
            if not done.wait(timeout=15.0):
                raise RecorderError("保存视频超时")
            status = writer.status()
            if status != AV.AVAssetWriterStatusCompleted:
                err = writer.error()
                raise RecorderError(f"保存视频失败：{err}")
        except RecorderError:
            raise
        except Exception as exc:  # noqa: BLE001
            raise RecorderError(f"保存视频失败：{exc}") from exc
        return path

    # ------------------------------------------------------------- 帧抓取
    def _capture_frame(self) -> None:
        if not self._recording or self._adaptor is None or self._input is None:
            return
        if not self._input.isReadyForMoreMediaData():
            return
        image = self._build_frame_image()
        if image is None:
            return
        try:
            pixel_buffer = self._image_to_pixel_buffer(image)
            if pixel_buffer is None:
                return
            timestamp = CoreMedia.CMTimeMake(self._frames, self.fps)
            if self._adaptor.appendPixelBuffer_withPresentationTime_(pixel_buffer, timestamp):
                self._frames += 1
        except Exception:  # noqa: BLE001
            # 单帧失败不中断整段录制
            return

    def _build_frame_image(self) -> Optional[QImage]:
        """主窗口画面 + 展开中的下拉列表 + 鼠标位置红点，缩放到固定录像尺寸。"""
        width, height = self._width, self._height
        if width <= 0 or height <= 0:
            return None
        src = self.widget.grab()
        if src.isNull() or src.width() <= 0 or src.height() <= 0:
            return None
        # src 在 Retina 屏可能是 2x 物理像素；弹窗/鼠标坐标是逻辑坐标，
        # 所以坐标缩放统一按逻辑尺寸算，绘制主画面时再按目标像素尺寸缩放。
        logical_w = max(1, self.widget.width())
        logical_h = max(1, self.widget.height())
        scale_x = width / float(logical_w)
        scale_y = height / float(logical_h)

        canvas = QImage(width, height, QImage.Format.Format_ARGB32)
        canvas.fill(QColor("#f5f5f7"))
        painter = QPainter(canvas)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing, True)
        painter.drawPixmap(0, 0, width, height, src)

        # 下拉列表等弹出控件是独立窗口，单独抓取并合成到主窗口坐标
        popup = QApplication.activePopupWidget()
        if popup is not None and popup.isVisible():
            try:
                popup_pix: QPixmap = popup.grab()
                if not popup_pix.isNull():
                    top_left = popup.mapToGlobal(QPoint(0, 0))
                    local = self.widget.mapFromGlobal(top_left)
                    px = int(round(local.x() * scale_x))
                    py = int(round(local.y() * scale_y))
                    pw = max(1, int(round(popup.width() * scale_x)))
                    ph = max(1, int(round(popup.height() * scale_y)))
                    painter.drawPixmap(px, py, pw, ph, popup_pix)
            except Exception:  # noqa: BLE001
                pass

        # 鼠标指针画成半透明红点，方便看清点击位置
        try:
            cursor_global = QCursor.pos()
            local_cur = self.widget.mapFromGlobal(cursor_global)
            if self.widget.rect().contains(local_cur):
                cx = local_cur.x() * scale_x
                cy = local_cur.y() * scale_y
                radius = 9.0
                painter.setPen(QColor(220, 38, 38, 230))
                painter.setBrush(QColor(239, 68, 68, 80))
                painter.drawEllipse(int(cx - radius), int(cy - radius), int(radius * 2), int(radius * 2))
        except Exception:  # noqa: BLE001
            pass

        painter.end()
        return canvas

    def _image_to_pixel_buffer(self, image: QImage):
        # Format_ARGB32 在小端机器内存布局为 B,G,R,A，正好对应 kCVPixelFormatType_32BGRA
        img = image.convertToFormat(QImage.Format.Format_ARGB32)
        width, height = self._width, self._height
        ret, pixel_buffer = Quartz.CVPixelBufferCreate(
            None, width, height, Quartz.kCVPixelFormatType_32BGRA, None, None
        )
        if ret != 0 or pixel_buffer is None:
            return None
        src_bytes = bytes(img.constBits())
        src_stride = img.bytesPerLine()
        row_bytes = width * 4
        Quartz.CVPixelBufferLockBaseAddress(pixel_buffer, 0)
        try:
            dst_stride = int(Quartz.CVPixelBufferGetBytesPerRow(pixel_buffer))
            base = Quartz.CVPixelBufferGetBaseAddress(pixel_buffer)
            dst_buf = base.as_buffer(dst_stride * height)
            for y in range(height):
                dst_start = y * dst_stride
                src_start = y * src_stride
                dst_buf[dst_start:dst_start + row_bytes] = src_bytes[src_start:src_start + row_bytes]
        finally:
            Quartz.CVPixelBufferUnlockBaseAddress(pixel_buffer, 0)
        return pixel_buffer
