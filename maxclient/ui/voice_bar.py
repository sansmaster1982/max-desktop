"""Compact voice composer. All microphone access belongs to the recorder."""
from __future__ import annotations

from collections import deque
from math import sqrt

from PySide6.QtCore import QElapsedTimer, QPointF, QRectF, QSize, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QIcon, QPainter, QPen, QPixmap, QPolygonF
from PySide6.QtWidgets import QHBoxLayout, QPushButton, QWidget

from ..core.i18n import tr
from .theme import palette_for
from .widgets.line_icon import line_icon


def _control_icon(kind, color):
    image = QPixmap(48, 48)
    image.fill(Qt.GlobalColor.transparent)
    image.setDevicePixelRatio(2)
    painter = QPainter(image)
    painter.setRenderHint(QPainter.RenderHint.Antialiasing)
    painter.setPen(Qt.PenStyle.NoPen)
    painter.setBrush(QColor(color))
    if kind == 'pause':
        for x in (5, 15):
            painter.drawRoundedRect(QRectF(x, 3.5, 4, 17), 1.5, 1.5)
    elif kind == 'resume':
        painter.drawPolygon(QPolygonF([QPointF(6, 3), QPointF(20, 12), QPointF(6, 21)]))
    else:
        pen = QPen(QColor(color), 2)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        pen.setJoinStyle(Qt.PenJoinStyle.RoundJoin)
        painter.setPen(pen)
        painter.setBrush(Qt.BrushStyle.NoBrush)
        painter.drawLine(12, 4, 12, 20)
        painter.drawPolyline(QPolygonF([QPointF(5, 11), QPointF(12, 4), QPointF(19, 11)]))
    painter.end()
    return QIcon(image)


class VoiceBar(QWidget):
    cancel_requested = Signal()
    pause_requested = Signal()
    send_requested = Signal()

    def __init__(self, settings, parent=None):
        super().__init__(parent)
        self._settings = settings
        self._clock = QElapsedTimer()
        self._timer = QTimer(self)
        self._timer.setInterval(33)
        self._timer.timeout.connect(self.update)
        self._peaks = deque(maxlen=1024)
        self._elapsed = 0
        self._paused = self._checking = self._muted = False
        self.setObjectName('VoiceBar')
        self.setAttribute(Qt.WidgetAttribute.WA_StyledBackground)
        self.setFixedHeight(62)
        row = QHBoxLayout(self)
        row.setContentsMargins(12, 10, 12, 10)
        row.setSpacing(2)

        def button(name, signal, size=36):
            control = QPushButton()
            control.setObjectName(name)
            control.setFixedSize(size, size)
            control.setIconSize(QSize(24, 24))
            control.setCursor(Qt.CursorShape.PointingHandCursor)
            control.clicked.connect(signal.emit)
            row.addWidget(control)
            return control

        self.cancel_btn = button('VoiceCancel', self.cancel_requested)
        row.addStretch(1)
        self.pause_btn = button('VoicePause', self.pause_requested)
        self.send_btn = button('VoiceSend', self.send_requested, 34)
        self.refresh()

    def refresh(self, language=None):
        self._language = language or self._settings.ui_language
        self._colors = p = palette_for(self._settings.theme)
        self._accent = accent = QColor(self._settings.accent)
        self.setStyleSheet(f"""
            #VoiceBar {{ background: {p.header}; border-top: 1px solid {p.border}; }}
            QPushButton {{ padding: 0; border-radius: 17px; background: transparent; }}
            QPushButton:hover {{ background: {p.hover}; }}
            QPushButton:pressed {{ background: {p.selected}; }}
            QPushButton:focus {{ border: 1px solid {p.text_dim}; }}
            #VoiceSend {{ background: {accent.name()}; }}
            #VoiceSend:hover {{ background: {accent.lighter(110).name()}; }}
            #VoiceSend:pressed {{ background: {accent.darker(110).name()}; }}
            #VoiceSend:disabled {{ background: {p.scrollbar}; }}
        """)
        self.cancel_btn.setIcon(line_icon('trash', p.danger))
        self.send_btn.setIcon(_control_icon('send', '#ffffff'))
        self._update_labels()

    def _update_labels(self):
        self.pause_btn.setIcon(_control_icon('resume' if self._paused else 'pause', self._accent))
        for button, text in (
                (self.cancel_btn, 'Отменить запись'),
                (self.pause_btn, 'Продолжить запись' if self._paused else 'Приостановить запись'),
                (self.send_btn, 'Остановить и отправить')):
            label = tr(text, self._language)
            button.setToolTip(label)
            button.setAccessibleName(label)
        if self._checking:
            status = 'Проверяем звук…'
        elif self._paused:
            status = 'Запись приостановлена'
        elif self._muted:
            status = 'Пока нет звука'
        else:
            status = 'Идёт запись'
        self._status = tr(status, self._language)
        self.setAccessibleName(self._status)
        self.setToolTip(self._status)
        self.update()

    def reset(self):
        self._timer.stop()
        self._clock.invalidate()
        self._elapsed = 0
        self._peaks.clear()
        self._paused = self._muted = self._checking = False
        for button in (self.cancel_btn, self.pause_btn, self.send_btn):
            button.setEnabled(True)
        self._update_labels()

    def begin(self):
        self.reset()
        self._clock.start()
        self._timer.start()

    def elapsed_ms(self):
        return self._elapsed + (self._clock.elapsed() if self._clock.isValid() else 0)

    def _freeze(self):
        self._elapsed = self.elapsed_ms()
        self._clock.invalidate()
        self._timer.stop()

    def set_paused(self, paused):
        if self._checking or paused == self._paused:
            return
        self._paused = paused
        if paused:
            self._freeze()
        else:
            self._clock.start()
            self._timer.start()
        self._update_labels()

    def set_checking(self):
        self._freeze()
        self._checking = True
        for button in (self.cancel_btn, self.pause_btn, self.send_btn):
            button.setEnabled(False)
        self._update_labels()

    def set_mute_warning(self, muted):
        if self._muted != muted:
            self._muted = muted
            self._update_labels()

    def set_level(self, level):
        if not self._clock.isValid():
            return
        # One peak per 50 ms of recording. A missing sample leaves a gap.
        tick = self.elapsed_ms() // 50
        peak = min(1., max(0., float(level)))
        if self._peaks and self._peaks[-1][0] == tick:
            peak = max(self._peaks.pop()[1], peak)
        self._peaks.append((tick, peak))

    def paintEvent(self, event):  # noqa: N802
        super().paintEvent(event)
        x = self.cancel_btn.geometry().right() + 3
        right = self.pause_btn.x() - 2
        if right <= x:
            return
        p = QPainter(self)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        y = self.height() / 2
        p.setPen(Qt.PenStyle.NoPen)
        p.setBrush(QColor(self._colors.selected))
        p.drawRoundedRect(QRectF(x, y - 18, right - x, 36), 16, 16)
        p.setClipRect(QRectF(x, y - 18, right - x, 36))
        dot = QColor(self._colors.text_dim if self._checking or self._paused else self._colors.danger)
        halo = QColor(dot)
        halo.setAlpha(65)
        p.setBrush(halo)
        p.drawEllipse(QPointF(x + 17, y), 10, 10)
        p.setBrush(dot)
        p.drawEllipse(QPointF(x + 17, y), 6, 6)

        ms = self.elapsed_ms()
        seconds, millis = divmod(ms, 1000)
        minutes, seconds = divmod(seconds, 60)
        clock = f'{minutes:02d}:{seconds:02d}'
        if right - x >= (200 if self._muted else 130):
            clock += f',{millis:03d}'
        compact = right - x < 200
        x += 30 if compact else 33
        right -= 7 if compact else 12
        p.setPen(QColor(self._colors.text))
        font = p.font()
        font.setPixelSize(15)
        p.setFont(font)
        flags = Qt.AlignmentFlag.AlignVCenter | Qt.AlignmentFlag.AlignLeft
        p.drawText(QRectF(x, y - 16, right - x, 32), flags, clock)
        x += p.fontMetrics().horizontalAdvance(clock) + 10
        if self._checking or self._paused or self._muted:
            font.setPixelSize(12 if compact else 13)
            p.setFont(font)
            if self._muted and not self._checking and not self._paused:
                p.setPen(dot)
            if right > x:
                text = p.fontMetrics().elidedText(self._status, Qt.TextElideMode.ElideRight, right - x)
                p.drawText(QRectF(x, y - 16, right - x, 32), flags, text)
                x += p.fontMetrics().horizontalAdvance(text) + 10
        count = max(0, (right - x) // 4)
        start = max(0, ms // 50 + 1 - count)
        baseline = QColor(self._accent)
        baseline.setAlpha(115)
        pen = QPen(baseline, 2)
        pen.setCapStyle(Qt.PenCapStyle.RoundCap)
        p.setPen(pen)
        for i in range(count):
            p.drawPoint(QPointF(x + i * 4, y))
        pen.setColor(self._accent)
        p.setPen(pen)
        for tick, peak in reversed(self._peaks):
            if tick < start:
                break
            if peak > 0:
                pos = x + (tick - start) * 4
                half = 12 * sqrt(peak)
                p.drawLine(QPointF(pos, y - half), QPointF(pos, y + half))
        p.end()
