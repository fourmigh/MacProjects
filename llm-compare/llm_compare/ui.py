"""主窗口：顶部输入，左右模型/档位选择，中间提示与耗时对比，下方左右回复。"""
from __future__ import annotations

import subprocess
import threading
import time
from pathlib import Path
from typing import Any, Optional

from PySide6.QtCore import QObject, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QPalette, QTextCursor
from PySide6.QtWidgets import (
    QComboBox,
    QFrame,
    QGridLayout,
    QHBoxLayout,
    QLabel,
    QMainWindow,
    QMessageBox,
    QPlainTextEdit,
    QPushButton,
    QSizePolicy,
    QStyle,
    QStyledItemDelegate,
    QVBoxLayout,
    QWidget,
)

from . import capability as C
from . import providers as P
from .recorder import RecorderError, WindowRecorder

STYLE = """
QWidget#root { background: #f5f5f7; }
QWidget#centerCol { background: transparent; }
QFrame#card { background: #ffffff; border: 1px solid #e1e2e7; border-radius: 10px; }
QFrame#centerPanel { background: #eef3ff; border: 1px solid #cddaf8; border-radius: 10px; }
QPlainTextEdit#inputEdit {
    background: #ffffff; border: 1px solid #d5d7de; border-radius: 8px;
    padding: 8px; font-size: 14px;
}
QPlainTextEdit#inputEdit:focus { border: 1px solid #2563eb; }
QPlainTextEdit#replyPane {
    background: #ffffff; border: 1px solid #e8e9ee; border-radius: 8px;
    padding: 8px; font-size: 14px;
}
QComboBox {
    background: #ffffff; border: 1px solid #d5d7de; border-radius: 6px;
    padding: 4px 8px; min-height: 24px; font-size: 13px;
}
QComboBox:disabled { color: #9aa0aa; background: #f1f2f5; }
QComboBox QAbstractItemView {
    background-color: #ffffff;
    color: #111827;
    border: 1px solid #d5d7de;
    outline: 0;
    selection-background-color: #2563eb;
    selection-color: #ffffff;
}
QComboBox QAbstractItemView::item {
    color: #111827;
    padding: 5px 8px;
    min-height: 24px;
}
QComboBox QAbstractItemView::item:selected,
QComboBox QAbstractItemView::item:hover {
    background-color: #2563eb;
    color: #ffffff;
}
QPushButton { border-radius: 6px; padding: 6px 12px; min-height: 24px; font-size: 13px; }
QPushButton#primary { background: #2563eb; color: #ffffff; font-weight: 600; border: none; }
QPushButton#primary:hover { background: #1d4ed8; }
QPushButton#primary:disabled { background: #b8c4e8; }
QPushButton#ghost { background: #ffffff; border: 1px solid #d5d7de; color: #33343a; }
QPushButton#ghost:hover { background: #f2f4f7; }
QPushButton#ghost:disabled { color: #a0a4ad; background: #f5f5f7; }
QPushButton#record {
    background: #ffffff; border: 1px solid #e11d48; color: #be123c; font-weight: 600;
}
QPushButton#record:hover { background: #fff1f2; }
QPushButton#recording {
    background: #e11d48; border: 1px solid #e11d48; color: #ffffff; font-weight: 600;
}
QPushButton#recording:hover { background: #be123c; }
QLabel#recordStatus { font-size: 11px; color: #6b7280; }
QLabel#sectionTitle { font-weight: 600; font-size: 13px; color: #33343a; }
QLabel#paneTitle { font-weight: 600; font-size: 13px; color: #33343a; }
QLabel#metricKey { color: #6b7280; font-size: 11px; }
QLabel#metricVal { color: #111827; font-size: 11px; font-weight: 500; }
QLabel#metricHead { color: #4b5563; font-size: 11px; font-weight: 600; }
QLabel#statusLine { font-size: 12px; color: #374151; }
QLabel#conclusion { font-size: 13px; font-weight: 600; color: #1d4ed8; }
QLabel#tipText { font-size: 11px; color: #6b7280; }
"""


class Bridge(QObject):
    """后台线程 -> 主线程 的信号桥。"""

    ollama_models = Signal(object)          # list[OllamaModel]
    cloud_models = Signal(object, object)   # list[CloudModel], default ref or None
    models_failed = Signal(str, str)        # side ("ollama"/"cloud"), message

    local_thinking = Signal(int, int)       # req_id, cumulative thinking chars
    local_delta = Signal(int, str)
    local_done = Signal(int, object)
    local_error = Signal(int, str)

    cloud_done = Signal(int, object, str)   # req_id, metrics, text
    cloud_error = Signal(int, str)


class InputEdit(QPlainTextEdit):
    send_requested = Signal()

    def keyPressEvent(self, event) -> None:  # noqa: N802 (Qt 命名)
        if event.key() in (Qt.Key.Key_Return, Qt.Key.Key_Enter) and (
            event.modifiers()
            & (Qt.KeyboardModifier.ControlModifier | Qt.KeyboardModifier.MetaModifier)
        ):
            self.send_requested.emit()
            return
        super().keyPressEvent(event)


class _ComboItemDelegate(QStyledItemDelegate):
    """下拉列表项自绘：确保当前/悬停项永远是蓝底白字，不依赖系统高亮色。"""

    BG = QColor("#ffffff")
    FG = QColor("#111827")
    HL_BG = QColor("#2563eb")
    HL_FG = QColor("#ffffff")

    def paint(self, painter, option, index) -> None:  # noqa: N802 (Qt 命名)
        painter.save()
        rect = option.rect
        highlighted = bool(
            option.state
            & (QStyle.StateFlag.State_Selected | QStyle.StateFlag.State_MouseOver)
        )
        if highlighted:
            painter.fillRect(rect, self.HL_BG)
            painter.setPen(self.HL_FG)
        else:
            painter.fillRect(rect, self.BG)
            painter.setPen(self.FG)
        text = str(index.data(Qt.ItemDataRole.DisplayRole) or "")
        text_rect = rect.adjusted(8, 0, -8, 0)
        elided = option.fontMetrics.elidedText(
            text, Qt.TextElideMode.ElideRight, max(0, text_rect.width())
        )
        painter.drawText(
            text_rect,
            int(Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft),
            elided,
        )
        painter.restore()

    def sizeHint(self, option, index) -> QSize:  # noqa: N802 (Qt 命名)
        size = super().sizeHint(option, index)
        return QSize(size.width(), max(size.height(), 28))


def _style_combo_popup(combo: QComboBox) -> None:
    """显式设置弹出列表的颜色与高亮对比度（避免深色字压深色底看不清）。"""
    view = combo.view()
    view.setStyleSheet("QAbstractItemView { background-color: #ffffff; border: 1px solid #d5d7de; outline: 0; }")
    pal = view.palette()
    pal.setColor(QPalette.ColorRole.Base, QColor("#ffffff"))
    pal.setColor(QPalette.ColorRole.Text, QColor("#111827"))
    pal.setColor(QPalette.ColorRole.Highlight, QColor("#2563eb"))
    pal.setColor(QPalette.ColorRole.HighlightedText, QColor("#ffffff"))
    view.setPalette(pal)
    combo.setItemDelegate(_ComboItemDelegate(combo))


def _append_text(edit: QPlainTextEdit, text: str) -> None:
    cursor = edit.textCursor()
    cursor.movePosition(QTextCursor.MoveOperation.End)
    cursor.insertText(text)
    edit.setTextCursor(cursor)
    edit.ensureCursorVisible()


def _fmt_s(ms: Optional[float]) -> str:
    if ms is None:
        return "—"
    return f"{ms / 1000.0:.2f} s"


def _fmt_ms(ms: Optional[float]) -> str:
    if ms is None:
        return "—"
    if ms < 1000:
        return f"{ms:.0f} ms"
    return f"{ms / 1000.0:.2f} s"


def _same_level(a: Any, b: Any) -> bool:
    return type(a) is type(b) and a == b


# 双方共用的思考强度档位（显示名，内部档位键）
TIER_OPTIONS: list[tuple[str, Optional[str]]] = [
    ("默认（不传）", None),
    ("低", "low"),
    ("中", "medium"),
    ("高", "high"),
]
_TIER_FRACTION = {"low": 0.0, "medium": 0.5, "high": 1.0}


def resolve_ollama_think(model: P.OllamaModel, tier: Optional[str]) -> Any:
    """把共用档位映射为 Ollama 模型的 think 参数；不支持的返回 None（不传）。"""
    if tier is None:
        return None
    values = model.thinking_values
    if values:
        levels = [v for v in values if isinstance(v, str)]
        if levels:
            frac = _TIER_FRACTION.get(tier, 0.5)
            i = int(round(frac * (len(levels) - 1)))
            return levels[max(0, min(len(levels) - 1, i))]
        if True in values:
            return True
        return None
    if model.supports_thinking:
        return True
    return None


def resolve_cloud_variant(model: P.CloudModel, tier: Optional[str]) -> Optional[str]:
    """把共用档位映射为 OpenCode 模型的 variant；不支持的返回 None（不传）。"""
    if tier is None:
        return None
    levels = [
        v for v in model.variants if v.lower() not in ("none", "off", "disabled", "default")
    ]
    if not levels:
        levels = list(model.variants)
    if not levels:
        return None
    frac = _TIER_FRACTION.get(tier, 0.5)
    i = int(round(frac * (len(levels) - 1)))
    return levels[max(0, min(len(levels) - 1, i))]


class MainWindow(QMainWindow):
    def __init__(self) -> None:
        super().__init__()
        self.setWindowTitle("LLM Compare — Ollama × OpenCode")
        self.resize(1320, 860)
        self.setMinimumSize(1040, 680)
        self.setStyleSheet(STYLE)

        self.bridge = Bridge(self)
        self._bind_bridge()

        self._ollama_models: list[P.OllamaModel] = []
        self._cloud_models: list[P.CloudModel] = []
        self._cloud_default_ref: Optional[tuple[str, str]] = None
        self._loads_pending = 0
        self._running = False
        self._req_seq = 0
        self._req_id = 0
        self._t0: Optional[float] = None
        self._cancel = threading.Event()
        self._local_finished = False
        self._cloud_finished = False
        self._local_metrics: Optional[dict] = None
        self._cloud_metrics: Optional[dict] = None
        self._local_error: Optional[str] = None
        self._cloud_error: Optional[str] = None
        self._local_phase = "等待响应"
        self._thinking_chars = 0

        self.timer = QTimer(self)
        self.timer.setInterval(100)
        self.timer.timeout.connect(self._on_tick)

        self._record_tick_timer = QTimer(self)
        self._record_tick_timer.setInterval(200)
        self._record_tick_timer.timeout.connect(self._on_record_tick)

        self._build_ui()
        self.recorder = WindowRecorder(self, fps=15)
        self._update_controls()
        self.refresh_models()

    # ------------------------------------------------------------------ UI
    def _bind_bridge(self) -> None:
        self.bridge.ollama_models.connect(self._on_ollama_models)
        self.bridge.cloud_models.connect(self._on_cloud_models)
        self.bridge.models_failed.connect(self._on_models_failed)
        self.bridge.local_thinking.connect(self._on_local_thinking)
        self.bridge.local_delta.connect(self._on_local_delta)
        self.bridge.local_done.connect(self._on_local_done)
        self.bridge.local_error.connect(self._on_local_error)
        self.bridge.cloud_done.connect(self._on_cloud_done)
        self.bridge.cloud_error.connect(self._on_cloud_error)

    def _build_ui(self) -> None:
        root = QWidget(objectName="root")
        self.setCentralWidget(root)
        outer = QVBoxLayout(root)
        outer.setContentsMargins(14, 14, 14, 14)
        outer.setSpacing(10)

        # ---- 顶部输入区
        top = QFrame(objectName="card")
        top_l = QHBoxLayout(top)
        top_l.setContentsMargins(10, 10, 10, 10)
        top_l.setSpacing(10)
        self.input = InputEdit(objectName="inputEdit")
        self.input.setPlaceholderText(
            "输入一段话，会同时发送给 Ollama 本地模型和 OpenCode 云端模型…（⌘↩ 发送）"
        )
        self.input.setMinimumHeight(92)
        self.input.setMaximumHeight(150)
        self.input.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self.input.send_requested.connect(self.on_send)
        top_l.addWidget(self.input, 1)

        btn_col = QVBoxLayout()
        btn_col.setSpacing(6)
        self.send_btn = QPushButton("发送  ⌘↩", objectName="primary")
        self.send_btn.setToolTip("同时发送给两边模型（⌘↩ / Ctrl+↩）")
        self.send_btn.clicked.connect(self.on_send)
        self.stop_btn = QPushButton("停止", objectName="ghost")
        self.stop_btn.clicked.connect(self.on_stop)
        self.refresh_btn = QPushButton("刷新模型", objectName="ghost")
        self.refresh_btn.clicked.connect(self.refresh_models)
        btn_col.addWidget(self.send_btn)
        btn_col.addWidget(self.stop_btn)
        btn_col.addWidget(self.refresh_btn)
        top_l.addLayout(btn_col)

        outer.addWidget(top)

        # ---- 三栏主体
        grid = QGridLayout()
        grid.setHorizontalSpacing(10)
        grid.setVerticalSpacing(10)
        grid.setColumnStretch(0, 1)
        grid.setColumnStretch(2, 1)

        # 左：Ollama 模型
        left_sel = QFrame(objectName="card")
        ll = QHBoxLayout(left_sel)
        ll.setContentsMargins(10, 8, 10, 8)
        ll.setSpacing(8)
        ll.addWidget(QLabel("Ollama 本地", objectName="sectionTitle"))
        self.ollama_combo = QComboBox()
        self.ollama_combo.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self.ollama_combo.setSizeAdjustPolicy(
            QComboBox.SizeAdjustPolicy.AdjustToMinimumContentsLengthWithIcon
        )
        self.ollama_combo.setMinimumContentsLength(14)
        self.ollama_combo.currentIndexChanged.connect(self._on_ollama_changed)
        _style_combo_popup(self.ollama_combo)
        ll.addWidget(self.ollama_combo, 1)

        # 右：OpenCode 云端模型
        right_sel = QFrame(objectName="card")
        rl = QHBoxLayout(right_sel)
        rl.setContentsMargins(10, 8, 10, 8)
        rl.setSpacing(8)
        rl.addWidget(QLabel("OpenCode 云端", objectName="sectionTitle"))
        self.cloud_combo = QComboBox()
        self.cloud_combo.setSizePolicy(QSizePolicy.Policy.Expanding, QSizePolicy.Policy.Fixed)
        self.cloud_combo.setSizeAdjustPolicy(
            QComboBox.SizeAdjustPolicy.AdjustToMinimumContentsLengthWithIcon
        )
        self.cloud_combo.setMinimumContentsLength(16)
        self.cloud_combo.currentIndexChanged.connect(self._on_cloud_changed)
        _style_combo_popup(self.cloud_combo)
        rl.addWidget(self.cloud_combo, 1)

        grid.addWidget(left_sel, 0, 0)
        grid.addWidget(right_sel, 0, 2)

        # 中：蓝色「提示与耗时」面板 + 下方独立的录像控件（两块分开，录像按钮不在蓝底里）
        center_col = QWidget(objectName="centerCol")
        center_col.setFixedWidth(280)
        center_col_layout = QVBoxLayout(center_col)
        center_col_layout.setContentsMargins(0, 0, 0, 0)
        center_col_layout.setSpacing(10)
        self.center_panel = self._build_center_panel()
        center_col_layout.addWidget(self.center_panel, 1)
        self.record_card = self._build_record_card()
        center_col_layout.addWidget(self.record_card)
        grid.addWidget(center_col, 0, 1, 2, 1)

        # 左下：本地回复
        left_card = QFrame(objectName="card")
        lcl = QVBoxLayout(left_card)
        lcl.setContentsMargins(10, 8, 10, 10)
        lcl.setSpacing(6)
        lcl.addWidget(QLabel("本地回复（Ollama · 流式）", objectName="paneTitle"))
        self.left_edit = QPlainTextEdit(objectName="replyPane")
        self.left_edit.setReadOnly(True)
        self.left_edit.setPlaceholderText("本地模型的回复会实时显示在这里…")
        lcl.addWidget(self.left_edit, 1)

        # 右下：云端回复
        right_card = QFrame(objectName="card")
        rcl = QVBoxLayout(right_card)
        rcl.setContentsMargins(10, 8, 10, 10)
        rcl.setSpacing(6)
        rcl.addWidget(QLabel("云端回复（OpenCode · 非流式）", objectName="paneTitle"))
        self.right_edit = QPlainTextEdit(objectName="replyPane")
        self.right_edit.setReadOnly(True)
        self.right_edit.setPlaceholderText("云端模型的回复返回后会显示在这里…")
        rcl.addWidget(self.right_edit, 1)

        grid.addWidget(left_card, 1, 0)
        grid.addWidget(right_card, 1, 2)
        grid.setRowStretch(1, 1)

        outer.addLayout(grid, 1)

    def _build_center_panel(self) -> QFrame:
        panel = QFrame(objectName="centerPanel")
        v = QVBoxLayout(panel)
        v.setContentsMargins(12, 12, 12, 12)
        v.setSpacing(6)

        v.addWidget(QLabel("提示与耗时", objectName="sectionTitle"))

        # 双方共用的思考/推理档位：选一个档位，两边按各自模型支持的档位就近映射
        tier_row = QHBoxLayout()
        tier_row.setSpacing(6)
        tier_row.addWidget(QLabel("思考档位（共用）", objectName="sectionTitle"))
        self.tier_combo = QComboBox()
        for label, value in TIER_OPTIONS:
            self.tier_combo.addItem(label, value)
        self.tier_combo.setToolTip(
            "双方共用的思考强度档位：默认不传参数；低/中/高会按各模型自身支持的档位"
            "就近映射（例如“中”在 Ollama qwen3.8 映射为 think=medium，在 DeepSeek 映射为 variant=high）。"
        )
        self.tier_combo.currentIndexChanged.connect(self._on_tier_changed)
        _style_combo_popup(self.tier_combo)
        tier_row.addWidget(self.tier_combo, 1)
        v.addLayout(tier_row)
        self.tier_map_label = QLabel("档位映射：选择模型后显示", objectName="metricKey")
        self.tier_map_label.setWordWrap(True)
        v.addWidget(self.tier_map_label)
        self.capability_label = QLabel("能力匹配：选择模型后显示", objectName="metricKey")
        self.capability_label.setWordWrap(True)
        v.addWidget(self.capability_label)

        self.local_status = QLabel("本地：就绪", objectName="statusLine")
        self.local_status.setWordWrap(True)
        self.local_status.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        self.cloud_status = QLabel("云端：就绪", objectName="statusLine")
        self.cloud_status.setWordWrap(True)
        self.cloud_status.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        v.addWidget(self.local_status)
        v.addWidget(self.cloud_status)

        line = QFrame()
        line.setFixedHeight(1)
        line.setStyleSheet("background: #cddaf8; border: none;")
        v.addWidget(line)

        grid = QGridLayout()
        grid.setHorizontalSpacing(6)
        grid.setVerticalSpacing(5)
        grid.addWidget(QLabel("指标", objectName="metricKey"), 0, 0)
        grid.addWidget(QLabel("本地", objectName="metricHead"), 0, 1)
        grid.addWidget(QLabel("云端", objectName="metricHead"), 0, 2)

        rows = [
            ("total", "总耗时"),
            ("ttft", "首 token"),
            ("content_ttft", "正文首字"),
            ("speed", "速度"),
            ("output", "输出"),
            ("prompt", "输入 tokens"),
            ("load", "加载耗时"),
        ]
        self.local_cells: dict[str, QLabel] = {}
        self.cloud_cells: dict[str, QLabel] = {}
        for i, (key, label) in enumerate(rows, start=1):
            grid.addWidget(QLabel(label, objectName="metricKey"), i, 0)
            lv = QLabel("—", objectName="metricVal")
            cv = QLabel("—", objectName="metricVal")
            lv.setWordWrap(True)
            cv.setWordWrap(True)
            lv.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
            cv.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
            grid.addWidget(lv, i, 1)
            grid.addWidget(cv, i, 2)
            self.local_cells[key] = lv
            self.cloud_cells[key] = cv
        grid.setColumnStretch(0, 0)
        grid.setColumnStretch(1, 1)
        grid.setColumnStretch(2, 1)
        v.addLayout(grid)

        self.conclusion = QLabel("", objectName="conclusion")
        self.conclusion.setWordWrap(True)
        self.conclusion.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        v.addWidget(self.conclusion)
        v.addStretch(1)

        self.tip = QLabel(
            "提示：两边同时发出请求。本地为流式输出；云端为非流式接口，"
            "返回后整段显示，等待时只更新计时。总耗时均从同一开始时刻计算。",
            objectName="tipText",
        )
        self.tip.setWordWrap(True)
        v.addWidget(self.tip)
        return panel

    def _build_record_card(self) -> QFrame:
        """独立于蓝色提示面板的录像控件卡片。"""
        card = QFrame(objectName="card")
        lay = QVBoxLayout(card)
        lay.setContentsMargins(10, 10, 10, 10)
        lay.setSpacing(6)

        self.record_btn = QPushButton("● 开始录像", objectName="record")
        self.record_btn.setToolTip(
            "把 LLMCompare 窗口画面录成 MP4，保存到 ~/Movies/LLMCompare/。"
            "再点一次停止并保存。只录本软件窗口，不需要屏幕录制权限。"
        )
        self.record_btn.clicked.connect(self.on_record_clicked)
        lay.addWidget(self.record_btn)

        self.record_status = QLabel("录像保存到 ~/Movies/LLMCompare/", objectName="recordStatus")
        self.record_status.setWordWrap(True)
        lay.addWidget(self.record_status)
        return card

    # ----------------------------------------------------------- 模型列表
    def refresh_models(self) -> None:
        if self._running or self._loads_pending > 0:
            return
        self._loads_pending = 2
        self._ollama_models = []
        self._cloud_models = []
        self._cloud_default_ref = None

        self.ollama_combo.blockSignals(True)
        self.ollama_combo.clear()
        self.ollama_combo.addItem("加载中…")
        self.ollama_combo.setEnabled(False)
        self.ollama_combo.blockSignals(False)

        self.cloud_combo.blockSignals(True)
        self.cloud_combo.clear()
        self.cloud_combo.addItem("加载中…")
        self.cloud_combo.setEnabled(False)
        self.cloud_combo.blockSignals(False)

        self.tier_map_label.setText("档位映射：选择模型后显示")
        self.capability_label.setText("能力匹配：选择模型后显示")
        self.capability_label.setStyleSheet("")
        self.local_status.setText("本地：正在获取模型列表…")
        self.cloud_status.setText("云端：正在获取模型列表…")
        self._update_controls()
        threading.Thread(target=self._load_models_worker, daemon=True).start()

    def _load_models_worker(self) -> None:
        try:
            models = P.list_ollama_models()
            self.bridge.ollama_models.emit(models)
        except Exception as exc:  # noqa: BLE001
            self.bridge.models_failed.emit("ollama", str(exc))
        try:
            models, default_ref = P.list_opencode_models()
            self.bridge.cloud_models.emit(models, default_ref)
        except Exception as exc:  # noqa: BLE001
            self.bridge.models_failed.emit("cloud", str(exc))

    def _current_ollama_model(self) -> Optional[P.OllamaModel]:
        idx = self.ollama_combo.currentIndex()
        if 0 <= idx < len(self._ollama_models):
            return self._ollama_models[idx]
        return None

    def _current_cloud_model(self) -> Optional[P.CloudModel]:
        ref = self.cloud_combo.currentData()
        if not isinstance(ref, str) or not ref:
            return None
        for m in self._cloud_models:
            if m.ref == ref:
                return m
        return None

    def _on_ollama_models(self, models: list[P.OllamaModel]) -> None:
        self._loads_pending = max(0, self._loads_pending - 1)
        self._ollama_models = list(models)
        self.ollama_combo.blockSignals(True)
        self.ollama_combo.clear()
        if models:
            for m in models:
                self.ollama_combo.addItem(m.name, m.name)
            names = [m.name for m in models]
            prefer = "qwen3.8:27b-mlx"
            idx = names.index(prefer) if prefer in names else 0
            self.ollama_combo.setCurrentIndex(idx)
            self.ollama_combo.blockSignals(False)
            self._update_ollama_tooltip()
            self.local_status.setText("本地：就绪")
        else:
            self.ollama_combo.addItem("没有可对话模型")
            self.ollama_combo.blockSignals(False)
            self.local_status.setText("本地：Ollama 里还没有对话模型，请先 ollama pull")
        # 本地模型列表就绪后，按能力档位刷新云端列表的标记与排序
        self._refresh_cloud_combo()
        self._update_tier_map()
        self._update_capability_label()
        self._update_controls()

    def _on_cloud_models(self, models: list[P.CloudModel], default_ref: Any) -> None:
        self._loads_pending = max(0, self._loads_pending - 1)
        self._cloud_models = list(models)
        if isinstance(default_ref, tuple) and len(default_ref) == 2:
            self._cloud_default_ref = (str(default_ref[0]), str(default_ref[1]))
        else:
            self._cloud_default_ref = None
        if models:
            self._refresh_cloud_combo(prefer_default=True)
            self._update_cloud_tooltip()
            self.cloud_status.setText("云端：就绪")
        else:
            self.cloud_combo.blockSignals(True)
            self.cloud_combo.clear()
            self.cloud_combo.addItem("没有可用的云端模型")
            self.cloud_combo.blockSignals(False)
            self.cloud_status.setText("云端：OpenCode 里没有可用的对话模型")
        self._update_tier_map()
        self._update_capability_label()
        self._update_controls()

    def _on_models_failed(self, side: str, message: str) -> None:
        self._loads_pending = max(0, self._loads_pending - 1)
        if side == "ollama":
            self._ollama_models = []
            self.ollama_combo.blockSignals(True)
            self.ollama_combo.clear()
            self.ollama_combo.addItem("Ollama 不可用")
            self.ollama_combo.blockSignals(False)
            self.local_status.setText(f"本地：{message}")
        else:
            self._cloud_models = []
            self.cloud_combo.blockSignals(True)
            self.cloud_combo.clear()
            self.cloud_combo.addItem("OpenCode 不可用")
            self.cloud_combo.blockSignals(False)
            self.cloud_status.setText(f"云端：{message}")
        self._update_tier_map()
        self._update_capability_label()
        self._update_controls()

    # ------------------------------------------------------- 档位/下拉联动
    def _on_ollama_changed(self, *_args) -> None:
        self._update_ollama_tooltip()
        self._refresh_cloud_combo()
        self._update_tier_map()
        self._update_capability_label()

    def _update_ollama_tooltip(self) -> None:
        m = self._current_ollama_model()
        if m is not None:
            extra = ""
            if m.thinking_values is not None:
                extra = f" · 支持档位：{', '.join(str(v) for v in m.thinking_values)}（默认 {m.thinking_default}）"
            elif m.supports_thinking:
                extra = " · 支持思考开/关"
            tier = C.LOCAL_TIERS.get(m.name)
            cap = f" · 能力档位：{C.tier_label(tier)}" if tier is not None else " · 能力档位：未分类"
            self.ollama_combo.setToolTip(f"Ollama 模型：{m.name}{extra}{cap}")

    def _on_cloud_changed(self, *_args) -> None:
        self._update_cloud_tooltip()
        self._update_tier_map()
        self._update_capability_label()

    def _on_tier_changed(self, *_args) -> None:
        self._update_tier_map()

    def _cloud_item_tooltip(
        self,
        m: P.CloudModel,
        kind: str,
        local_tier: Optional[int],
        cloud_tier: Optional[int],
        local_name: str,
    ) -> str:
        extra = f"支持档位：{', '.join(m.variants)}" if m.variants else "无额外推理档位"
        if not local_name:
            cap = "未选择本地模型"
        elif kind == "peer":
            cap = f"与本地 {local_name} 能力相近（{C.tier_label(local_tier)}）"
        elif kind == "stronger":
            cap = (
                f"比本地 {local_name} 明显更强（云端 {C.tier_label(cloud_tier)}"
                f" / 本地 {C.tier_label(local_tier)}）"
            )
        elif kind == "weaker":
            cap = (
                f"比本地 {local_name} 明显更弱（云端 {C.tier_label(cloud_tier)}"
                f" / 本地 {C.tier_label(local_tier)}）"
            )
        else:
            cap = "能力档位未分类，无法判断与本地模型的差距"
        return f"OpenCode 云端模型：{m.ref} · {extra} · {cap}"

    def _refresh_cloud_combo(self, prefer_default: bool = False) -> None:
        """按当前本地模型的能力档位，给云端模型加前缀标记并把相近项置顶。"""
        if not self._cloud_models:
            return
        prev_ref = None if prefer_default else self.cloud_combo.currentData()
        if not isinstance(prev_ref, str) or not prev_ref:
            prev_ref = None

        local_model = self._current_ollama_model()
        local_name = local_model.name if local_model is not None else ""
        entries: list[tuple[int, int, P.CloudModel, str, Optional[int], Optional[int], str]] = []
        for original_idx, m in enumerate(self._cloud_models):
            kind = "unknown"
            local_tier: Optional[int] = None
            cloud_tier: Optional[int] = None
            if local_name:
                kind, local_tier, cloud_tier = C.compare_to_local(local_name, m.model_id)
            prefix = C.MARKERS.get(kind, "") if local_name else ""
            sort_key = 0 if kind == "peer" else 1
            entries.append((sort_key, original_idx, m, kind, local_tier, cloud_tier, prefix + m.label))
        entries.sort(key=lambda e: (e[0], e[1]))

        target_ref = prev_ref
        if target_ref is None:
            if self._cloud_default_ref is not None:
                for m in self._cloud_models:
                    if (m.provider_id, m.model_id) == self._cloud_default_ref:
                        target_ref = m.ref
                        break
            if target_ref is None:
                target_ref = self._cloud_models[0].ref

        self.cloud_combo.blockSignals(True)
        self.cloud_combo.clear()
        selected_idx = 0
        for i, (_sort_key, _orig, m, kind, lt, ct, label) in enumerate(entries):
            self.cloud_combo.addItem(label, m.ref)
            self.cloud_combo.setItemData(
                i, self._cloud_item_tooltip(m, kind, lt, ct, local_name), Qt.ItemDataRole.ToolTipRole
            )
            if m.ref == target_ref:
                selected_idx = i
        self.cloud_combo.setCurrentIndex(selected_idx)
        self.cloud_combo.blockSignals(False)
        self._update_cloud_tooltip()

    def _update_cloud_tooltip(self) -> None:
        m = self._current_cloud_model()
        if m is None:
            return
        local_model = self._current_ollama_model()
        local_name = local_model.name if local_model is not None else ""
        kind, lt, ct = ("unknown", None, None)
        if local_name:
            kind, lt, ct = C.compare_to_local(local_name, m.model_id)
        self.cloud_combo.setToolTip(self._cloud_item_tooltip(m, kind, lt, ct, local_name))

    def _update_capability_label(self) -> None:
        om = self._current_ollama_model()
        cm = self._current_cloud_model()
        if om is None or cm is None:
            self.capability_label.setText("能力匹配：选择模型后显示")
            self.capability_label.setStyleSheet("")
            return
        kind, lt, ct = C.compare_to_local(om.name, cm.model_id)
        if kind == "peer":
            self.capability_label.setStyleSheet("color: #15803d;")
            self.capability_label.setText(f"✅ 能力相近（同为{C.tier_label(lt)}）")
        elif kind == "stronger":
            self.capability_label.setStyleSheet("color: #b45309;")
            self.capability_label.setText(
                f"↑ 云端明显更强（云端 {C.tier_label(ct)} / 本地 {C.tier_label(lt)}），对比差距较大"
            )
        elif kind == "weaker":
            self.capability_label.setStyleSheet("color: #b45309;")
            self.capability_label.setText(
                f"↓ 云端明显更弱（云端 {C.tier_label(ct)} / 本地 {C.tier_label(lt)}），对比差距较大"
            )
        else:
            self.capability_label.setStyleSheet("color: #6b7280;")
            self.capability_label.setText("能力匹配：未分类，无法判断与本地模型的差距")

    def _update_tier_map(self) -> None:
        """展示共用档位在当前两个模型上分别映射成什么参数。"""
        om = self._current_ollama_model()
        cm = self._current_cloud_model()
        tier = self.tier_combo.currentData()
        if om is None or cm is None:
            self.tier_map_label.setText("档位映射：选择模型后显示")
            return
        think = resolve_ollama_think(om, tier)
        variant = resolve_cloud_variant(cm, tier)
        if tier is None:
            self.tier_map_label.setText("档位映射：默认（两边均不传档位参数）")
            return
        think_txt = "不传" if think is None else (
            ("true" if think else "false") if isinstance(think, bool) else str(think)
        )
        var_txt = "不传" if variant is None else str(variant)
        self.tier_map_label.setText(f"档位映射：本地 think={think_txt} · 云端 variant={var_txt}")

    def _update_controls(self) -> None:
        loading = self._loads_pending > 0
        has_both = bool(self._ollama_models) and bool(self._cloud_models)
        self.send_btn.setEnabled(not self._running and not loading and has_both)
        self.stop_btn.setEnabled(self._running)
        self.refresh_btn.setEnabled(not self._running and not loading)
        self.refresh_btn.setText("加载中…" if loading else "刷新模型")
        self.ollama_combo.setEnabled(not self._running and not loading and bool(self._ollama_models))
        self.cloud_combo.setEnabled(not self._running and not loading and bool(self._cloud_models))
        self.tier_combo.setEnabled(not self._running and not loading and has_both)

    # ------------------------------------------------------------- 发送/停止
    def on_send(self) -> None:
        if self._running or self._loads_pending > 0:
            return
        prompt = self.input.toPlainText().strip()
        if not prompt:
            self.local_status.setText("提示：请先输入一段话")
            self.cloud_status.setText("云端：就绪")
            self.input.setFocus()
            return
        local_model = self._current_ollama_model()
        cloud_model = self._current_cloud_model()
        if local_model is None or cloud_model is None:
            self.local_status.setText("提示：请先确认左右模型都已加载")
            return

        tier = self.tier_combo.currentData()
        think = resolve_ollama_think(local_model, tier)
        variant = resolve_cloud_variant(cloud_model, tier)

        self._req_seq += 1
        rid = self._req_seq
        self._req_id = rid
        self._running = True
        self._cancel = threading.Event()
        self._t0 = time.perf_counter()

        self._local_finished = False
        self._cloud_finished = False
        self._local_metrics = None
        self._cloud_metrics = None
        self._local_error = None
        self._cloud_error = None
        self._local_phase = "等待响应"
        self._thinking_chars = 0

        self.left_edit.clear()
        self.right_edit.clear()
        self._reset_metrics()
        self.conclusion.setStyleSheet("")
        self.conclusion.setText("")
        think_txt = "不传" if think is None else (
            ("true" if think else "false") if isinstance(think, bool) else str(think)
        )
        var_txt = "不传" if variant is None else str(variant)
        self.local_status.setText(f"本地：等待响应 · {local_model.name} · think={think_txt}")
        self.cloud_status.setText(f"云端：等待响应 · {cloud_model.model_id} · variant={var_txt}")

        self._update_controls()
        self.timer.start()

        threading.Thread(
            target=self._ollama_worker,
            args=(rid, local_model.name, prompt, think, self._t0, self._cancel),
            daemon=True,
        ).start()
        threading.Thread(
            target=self._cloud_worker,
            args=(rid, cloud_model, variant, prompt, self._t0, self._cancel),
            daemon=True,
        ).start()

    def on_stop(self) -> None:
        if not self._running:
            return
        self._cancel.set()
        self._running = False
        self.timer.stop()
        self.local_status.setText("本地：已停止")
        self.cloud_status.setText("云端：已停止")
        self.conclusion.setStyleSheet("color: #6b7280;")
        self.conclusion.setText("已停止")
        self._update_controls()

    def _is_current(self, rid: int) -> bool:
        return self._running and rid == self._req_id

    # -------------------------------------------------------------- 工作线程
    def _ollama_worker(
        self,
        rid: int,
        model: str,
        prompt: str,
        think: Any,
        t0: float,
        cancel: threading.Event,
    ) -> None:
        first_ms: Optional[float] = None
        content_ms: Optional[float] = None
        thinking_chars = 0
        chars = 0
        final: Optional[dict] = None
        try:
            for kind, payload in P.ollama_chat_stream(model, prompt, think):
                if cancel.is_set():
                    return
                now = time.perf_counter()
                if kind == "thinking":
                    if first_ms is None:
                        first_ms = (now - t0) * 1000.0
                    thinking_chars += len(payload)
                    self.bridge.local_thinking.emit(rid, thinking_chars)
                elif kind == "content":
                    if first_ms is None:
                        first_ms = (now - t0) * 1000.0
                    if content_ms is None:
                        content_ms = (now - t0) * 1000.0
                    chars += len(payload)
                    self.bridge.local_delta.emit(rid, payload)
                elif kind == "done":
                    final = payload
            if cancel.is_set():
                return
            end = time.perf_counter()
            if final is None:
                raise P.ProviderError("Ollama 没有返回完成标记（连接可能已中断）")
            eval_count = int(final.get("eval_count") or 0)
            eval_dur = float(final.get("eval_duration") or 0) / 1e9
            prompt_count = int(final.get("prompt_eval_count") or 0)
            metrics = {
                "total_ms": (end - t0) * 1000.0,
                "ttft_ms": first_ms,
                "content_ttft_ms": content_ms,
                "load_ms": float(final.get("load_duration") or 0) / 1e6,
                "prompt_tokens": prompt_count,
                "output_tokens": eval_count,
                "gen_tok_s": (eval_count / eval_dur) if eval_dur > 0 else 0.0,
                "chars": chars,
                "thinking_chars": thinking_chars,
            }
            self.bridge.local_done.emit(rid, metrics)
        except Exception as exc:  # noqa: BLE001
            if not cancel.is_set():
                self.bridge.local_error.emit(rid, str(exc))

    def _cloud_worker(
        self,
        rid: int,
        cloud: P.CloudModel,
        variant: Optional[str],
        prompt: str,
        t0: float,
        cancel: threading.Event,
    ) -> None:
        try:
            text = P.opencode_generate(prompt, cloud.provider_id, cloud.model_id, variant)
            if cancel.is_set():
                return
            end = time.perf_counter()
            total_ms = (end - t0) * 1000.0
            chars = len(text)
            metrics = {
                "total_ms": total_ms,
                "chars": chars,
                "chars_per_s": (chars / (total_ms / 1000.0)) if total_ms > 0 else 0.0,
            }
            self.bridge.cloud_done.emit(rid, metrics, text)
        except Exception as exc:  # noqa: BLE001
            if not cancel.is_set():
                self.bridge.cloud_error.emit(rid, str(exc))

    # --------------------------------------------------------------- 回调槽
    def _on_local_thinking(self, rid: int, chars: int) -> None:
        if not self._is_current(rid):
            return
        self._local_phase = "思考中"
        self._thinking_chars = chars

    def _on_local_delta(self, rid: int, text: str) -> None:
        if not self._is_current(rid):
            return
        self._local_phase = "生成中"
        _append_text(self.left_edit, text)

    def _on_local_done(self, rid: int, metrics: dict) -> None:
        if not self._is_current(rid):
            return
        self._local_finished = True
        self._local_metrics = metrics
        self.local_status.setText(f"本地：完成 · {metrics['total_ms'] / 1000.0:.2f} s")
        self._fill_local_metrics(metrics)
        self._maybe_finish()

    def _on_local_error(self, rid: int, message: str) -> None:
        if not self._is_current(rid):
            return
        self._local_finished = True
        self._local_error = message
        self.local_status.setText("本地：失败")
        if self.left_edit.toPlainText().strip():
            _append_text(self.left_edit, f"\n\n[错误] {message}")
        else:
            self.left_edit.setPlainText(f"错误：{message}")
        self._maybe_finish()

    def _on_cloud_done(self, rid: int, metrics: dict, text: str) -> None:
        if not self._is_current(rid):
            return
        self._cloud_finished = True
        self._cloud_metrics = metrics
        self.right_edit.setPlainText(text)
        self.cloud_status.setText(f"云端：完成 · {metrics['total_ms'] / 1000.0:.2f} s")
        self._fill_cloud_metrics(metrics)
        self._maybe_finish()

    def _on_cloud_error(self, rid: int, message: str) -> None:
        if not self._is_current(rid):
            return
        self._cloud_finished = True
        self._cloud_error = message
        self.cloud_status.setText("云端：失败")
        self.right_edit.setPlainText(f"错误：{message}")
        self._maybe_finish()

    def _on_tick(self) -> None:
        if not self._running or self._t0 is None:
            return
        elapsed = time.perf_counter() - self._t0
        if not self._local_finished:
            if self._local_phase == "思考中":
                self.local_status.setText(
                    f"本地：思考中（{self._thinking_chars} 字） · {elapsed:.1f} s"
                )
            else:
                self.local_status.setText(f"本地：{self._local_phase} · {elapsed:.1f} s")
        if not self._cloud_finished:
            self.cloud_status.setText(f"云端：等待响应（非流式） · {elapsed:.1f} s")

    # ---------------------------------------------------------------- 指标
    def _reset_metrics(self) -> None:
        for cells in (self.local_cells, self.cloud_cells):
            for label in cells.values():
                label.setText("—")
                label.setToolTip("")

    def _fill_local_metrics(self, m: dict) -> None:
        c = self.local_cells
        c["total"].setText(_fmt_s(m.get("total_ms")))
        c["ttft"].setText(_fmt_ms(m.get("ttft_ms")))
        c["content_ttft"].setText(_fmt_ms(m.get("content_ttft_ms")))
        c["speed"].setText(f"{m.get('gen_tok_s', 0.0):.1f} tok/s")
        c["speed"].setToolTip("按 Ollama 返回的 eval_count / eval_duration 计算（仅生成阶段）")
        c["output"].setText(f"{m.get('output_tokens', 0)} tokens")
        if m.get("thinking_chars"):
            c["output"].setToolTip(f"另有思考内容 {m['thinking_chars']} 字")
        c["prompt"].setText(str(m.get("prompt_tokens", 0)))
        c["load"].setText(_fmt_ms(m.get("load_ms")))

    def _fill_cloud_metrics(self, m: dict) -> None:
        c = self.cloud_cells
        c["total"].setText(_fmt_s(m.get("total_ms")))
        c["ttft"].setText("—")
        c["ttft"].setToolTip("该非流式接口不返回首字时间")
        c["content_ttft"].setText("—")
        c["speed"].setText(f"{m.get('chars_per_s', 0.0):.1f} 字/s")
        c["speed"].setToolTip("输出字数 / 总耗时（包含等待首字的时间）")
        c["output"].setText(f"{m.get('chars', 0)} 字")
        c["prompt"].setText("—")
        c["load"].setText("—")

    def _maybe_finish(self) -> None:
        if not (self._local_finished and self._cloud_finished):
            return
        self.timer.stop()
        self._running = False
        self._update_controls()
        if self._local_error or self._cloud_error or not self._local_metrics or not self._cloud_metrics:
            self.conclusion.setStyleSheet("color: #b45309;")
            self.conclusion.setText("一侧请求失败，无法完成对比")
            return
        lt = float(self._local_metrics["total_ms"])
        ct = float(self._cloud_metrics["total_ms"])
        self.conclusion.setStyleSheet("")
        if lt <= 0 or ct <= 0:
            self.conclusion.setText("无法计算耗时对比")
        elif lt < ct:
            self.conclusion.setText(
                f"🏁 本地更快：快 {_fmt_s(ct - lt)}（约 {ct / lt:.1f}×）"
            )
        elif ct < lt:
            self.conclusion.setText(
                f"🏁 云端更快：快 {_fmt_s(lt - ct)}（约 {lt / ct:.1f}×）"
            )
        else:
            self.conclusion.setText("🏁 两边总耗时相同")

    # ---------------------------------------------------------------- 录像
    def _set_record_button_style(self, recording: bool) -> None:
        self.record_btn.setObjectName("recording" if recording else "record")
        style = self.record_btn.style()
        style.unpolish(self.record_btn)
        style.polish(self.record_btn)
        self.record_btn.update()

    def on_record_clicked(self) -> None:
        if self.recorder.recording:
            self.stop_recording(show_dialog=True)
        else:
            self.start_recording()

    def start_recording(self) -> None:
        if self.recorder.recording:
            return
        try:
            self.recorder.start()
        except RecorderError as exc:
            self.record_status.setText(f"录像启动失败：{exc}")
            self.record_status.setToolTip(str(exc))
            return
        self._set_record_button_style(True)
        self.record_btn.setText("■ 停止录像 00:00")
        self.record_status.setText("录制中… 再点一次按钮停止并保存")
        self.record_status.setToolTip("")
        self._record_tick_timer.start()

    def stop_recording(self, show_dialog: bool = True) -> None:
        self._record_tick_timer.stop()
        try:
            path = self.recorder.stop()
        except RecorderError as exc:
            self._set_record_button_style(False)
            self.record_btn.setText("● 开始录像")
            self.record_status.setText(f"录像保存失败：{exc}")
            self.record_status.setToolTip(str(exc))
            return
        self._set_record_button_style(False)
        self.record_btn.setText("● 开始录像")
        display_path = path.replace(str(Path.home()), "~", 1)
        self.record_status.setText(f"已保存：{display_path}")
        self.record_status.setToolTip(path)
        if show_dialog and path:
            self._show_recording_saved_dialog(path)

    def _on_record_tick(self) -> None:
        if not self.recorder.recording:
            self._record_tick_timer.stop()
            return
        secs = int(self.recorder.elapsed_s)
        self.record_btn.setText(f"■ 停止录像 {secs // 60:02d}:{secs % 60:02d}")

    def _show_recording_saved_dialog(self, path: str) -> None:
        box = QMessageBox(self)
        box.setIcon(QMessageBox.Icon.Information)
        box.setWindowTitle("录像已保存")
        box.setText("录像已保存到：")
        box.setInformativeText(path)
        box.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        reveal_btn = box.addButton("在访达中显示", QMessageBox.ButtonRole.AcceptRole)
        box.addButton("关闭", QMessageBox.ButtonRole.RejectRole)
        box.exec()
        if box.clickedButton() is reveal_btn:
            try:
                subprocess.Popen(["open", "-R", path])
            except OSError:
                pass

    def closeEvent(self, event) -> None:  # noqa: N802 (Qt 命名)
        if getattr(self, "recorder", None) is not None and self.recorder.recording:
            self._record_tick_timer.stop()
            try:
                self.recorder.stop()
            except RecorderError:
                pass
        super().closeEvent(event)
