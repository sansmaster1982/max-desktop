#!/usr/bin/env python3
"""Запуск MAXIM: python run.py"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

if __name__ == "__main__":
    from PySide6.QtCore import QCoreApplication, Qt
    QCoreApplication.setAttribute(Qt.ApplicationAttribute.AA_ShareOpenGLContexts)
    if '--check-calls' in sys.argv:
        from maxclient.ui.call_check import check_calls
        sys.exit(check_calls())
    from maxclient.app import main
    sys.exit(main())
