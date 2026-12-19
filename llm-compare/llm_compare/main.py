"""应用入口。"""
from __future__ import annotations

import sys


def main() -> int:
    from PySide6.QtGui import QFont
    from PySide6.QtWidgets import QApplication

    from .ui import MainWindow

    app = QApplication(sys.argv)
    app.setApplicationName("LLMCompare")
    app.setOrganizationName("caojun")
    app.setStyle("Fusion")
    font = QFont()
    font.setFamily("PingFang SC")
    font.setPointSize(13)
    app.setFont(font)
    window = MainWindow()
    window.show()
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
