"""Interactive PTY + VT100 (pyte) WebSocket bridge for Pixelorama's built-in Terminal.

Allows running real interactive CLI/TUI apps (bash, zsh, agy, claude, vim, etc.)
inside Pixelorama's AgentTerminalPanel.
"""

from __future__ import annotations

import argparse
import asyncio
import fcntl
import json
import os
import pty
import signal
import struct
import subprocess
import termios
from typing import Any

import pyte
import websockets


ANSI_16 = {
    "black": "#1E222A",
    "red": "#E06C75",
    "green": "#98C379",
    "brown": "#E5C07B",
    "yellow": "#E5C07B",
    "blue": "#61AFEF",
    "magenta": "#C678DD",
    "cyan": "#56B6C2",
    "white": "#ABB2BF",
    "brightblack": "#5C6370",
    "brightred": "#F4707A",
    "brightgreen": "#A9DC76",
    "brightbrown": "#FFD866",
    "brightyellow": "#FFD866",
    "brightblue": "#78B8FF",
    "brightmagenta": "#D88CE8",
    "brightcyan": "#6CE0EE",
    "brightwhite": "#FFFFFF",
    "default": "",
}

DEFAULT_FG = "#DCDFE4"
DEFAULT_BG = "#14171F"
CURSOR_BG = "#61AFEF"
CURSOR_FG = "#14171F"


def _resolve_color(col: str, fallback: str = "") -> str:
    if not col or col == "default":
        return fallback
    if col in ANSI_16:
        return ANSI_16[col]
    # pyte stores 24-bit/256-color hex strings as 6 hex chars without '#'
    if len(col) == 6:
        try:
            int(col, 16)
            return f"#{col}"
        except ValueError:
            pass
    if col.startswith("#") and len(col) in (7, 9):
        return col
    return fallback


def _escape_bbcode(ch: str) -> str:
    if ch == "[":
        return "[lb]"
    return ch


def render_screen_bbcode(screen: pyte.Screen) -> str:
    """Render pyte.Screen cells to compact Godot RichTextLabel BBCode."""
    lines_out: list[str] = []
    cx = screen.cursor.x
    cy = screen.cursor.y
    cursor_hidden = getattr(screen.cursor, "hidden", False)

    for y in range(screen.lines):
        row = screen.buffer[y]
        parts: list[str] = []
        run_text: list[str] = []
        run_style: tuple[str, str, bool] | None = None

        def flush() -> None:
            if not run_text:
                return
            text = "".join(run_text)
            run_text.clear()
            if run_style is None:
                parts.append(text)
                return
            fg, bg, bold = run_style
            wrapped = text
            if bold:
                wrapped = f"[b]{wrapped}[/b]"
            if fg:
                wrapped = f"[color={fg}]{wrapped}[/color]"
            if bg:
                wrapped = f"[bgcolor={bg}]{wrapped}[/bgcolor]"
            parts.append(wrapped)

        for x in range(screen.columns):
            cell = row[x]
            ch = cell.data if cell.data else " "
            # Skip wide-char continuation placeholder
            if ch == "":
                continue

            is_cursor = (not cursor_hidden) and (x == cx and y == cy)
            if is_cursor:
                fg = CURSOR_FG
                bg = CURSOR_BG
                bold = True
            else:
                fg = _resolve_color(cell.fg, "")
                bg = _resolve_color(cell.bg, "")
                if cell.reverse:
                    fg, bg = (bg or DEFAULT_BG), (fg or DEFAULT_FG)
                bold = bool(cell.bold)

            style = (fg, bg, bold)
            if style != run_style:
                flush()
                run_style = style
            run_text.append(_escape_bbcode(ch))

        flush()
        lines_out.append("".join(parts))

    return "\n".join(lines_out)


class PtySession:
    """Manages one interactive POSIX PTY child process + pyte VT100 screen."""

    def __init__(self, cwd: str, cols: int = 100, rows: int = 28) -> None:
        self.cwd = cwd if os.path.isdir(cwd) else os.path.expanduser("~")
        self.cols = max(20, cols)
        self.rows = max(5, rows)
        self.screen = pyte.Screen(self.cols, self.rows)
        self.stream = pyte.ByteStream(self.screen)
        self.master_fd: int | None = None
        self.proc: subprocess.Popen[bytes] | None = None
        self.dirty = True
        self.shell_name = os.path.basename(os.environ.get("SHELL", "/bin/bash"))
        self._loop: asyncio.AbstractEventLoop | None = None

    def start(self, loop: asyncio.AbstractEventLoop) -> None:
        self.stop()
        self._loop = loop
        master_fd, slave_fd = pty.openpty()
        self._set_winsize(master_fd, self.rows, self.cols)

        shell = os.environ.get("SHELL", "/bin/bash")
        if not os.path.exists(shell):
            shell = "/bin/sh"
        self.shell_name = os.path.basename(shell)

        env = os.environ.copy()
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env.setdefault("PIXELORAMA_WS_URL", "ws://127.0.0.1:18765")

        self.proc = subprocess.Popen(
            [shell, "-i"],
            cwd=self.cwd,
            env=env,
            stdin=slave_fd,
            stdout=slave_fd,
            stderr=slave_fd,
            start_new_session=True,
            close_fds=True,
        )
        os.close(slave_fd)
        os.set_blocking(master_fd, False)
        self.master_fd = master_fd
        self.screen.reset()
        self.dirty = True
        loop.add_reader(master_fd, self._on_readable)

    def _on_readable(self) -> None:
        if self.master_fd is None:
            return
        try:
            while True:
                data = os.read(self.master_fd, 65536)
                if not data:
                    self._handle_eof()
                    break
                self.stream.feed(data)
                self.dirty = True
        except BlockingIOError:
            pass
        except OSError:
            self._handle_eof()

    def _handle_eof(self) -> None:
        if self._loop is not None and self.master_fd is not None:
            try:
                self._loop.remove_reader(self.master_fd)
            except Exception:
                pass
        self.stream.feed(b"\r\n\x1b[33m[Process exited. Click 'Restart Shell' to start a new session.]\x1b[0m\r\n")
        self.dirty = True

    def write(self, text: str) -> None:
        if self.master_fd is None:
            return
        try:
            os.write(self.master_fd, text.encode("utf-8"))
        except OSError:
            pass

    def resize(self, cols: int, rows: int) -> None:
        cols = max(20, min(cols, 300))
        rows = max(5, min(rows, 120))
        if cols == self.cols and rows == self.rows:
            return
        self.cols = cols
        self.rows = rows
        self.screen.resize(rows, cols)
        if self.master_fd is not None:
            self._set_winsize(self.master_fd, rows, cols)
        self.dirty = True

    @staticmethod
    def _set_winsize(fd: int, rows: int, cols: int) -> None:
        try:
            winsize = struct.pack("HHHH", rows, cols, 0, 0)
            fcntl.ioctl(fd, termios.TIOCSWINSZ, winsize)
        except OSError:
            pass

    def stop(self) -> None:
        if self._loop is not None and self.master_fd is not None:
            try:
                self._loop.remove_reader(self.master_fd)
            except Exception:
                pass
        if self.master_fd is not None:
            try:
                os.close(self.master_fd)
            except OSError:
                pass
            self.master_fd = None
        if self.proc is not None:
            try:
                os.killpg(os.getpgid(self.proc.pid), signal.SIGHUP)
            except Exception:
                pass
            try:
                self.proc.terminate()
                self.proc.wait(timeout=1.0)
            except Exception:
                try:
                    self.proc.kill()
                except Exception:
                    pass
            self.proc = None


async def serve(host: str, port: int, cwd: str, cols: int, rows: int) -> None:
    loop = asyncio.get_running_loop()
    session = PtySession(cwd=cwd, cols=cols, rows=rows)
    session.start(loop)
    clients: set[Any] = set()

    async def broadcast_loop() -> None:
        while True:
            await asyncio.sleep(1.0 / 30.0)
            if session.dirty and clients:
                session.dirty = False
                payload = json.dumps(
                    {
                        "type": "screen",
                        "shell": session.shell_name,
                        "cols": session.cols,
                        "rows": session.rows,
                        "cursor": [session.screen.cursor.x, session.screen.cursor.y],
                        "bbcode": render_screen_bbcode(session.screen),
                    }
                )
                dead = []
                for ws in list(clients):
                    try:
                        await ws.send(payload)
                    except Exception:
                        dead.append(ws)
                for ws in dead:
                    clients.discard(ws)

    async def handler(ws: Any) -> None:
        clients.add(ws)
        session.dirty = True
        try:
            async for raw in ws:
                try:
                    msg = json.loads(raw)
                except json.JSONDecodeError:
                    continue
                mtype = msg.get("type")
                if mtype == "input":
                    session.write(str(msg.get("data", "")))
                elif mtype == "resize":
                    session.resize(int(msg.get("cols", session.cols)), int(msg.get("rows", session.rows)))
                elif mtype == "restart":
                    session.start(loop)
        except websockets.exceptions.ConnectionClosed:
            pass
        finally:
            clients.discard(ws)

    broadcaster = asyncio.create_task(broadcast_loop())
    try:
        async with websockets.serve(
            handler,
            host,
            port,
            max_size=8 * 1024 * 1024,
            ping_interval=None,
            ping_timeout=None,
        ):
            print(f"[PtyBridge] Listening on ws://{host}:{port} (shell={session.shell_name})", flush=True)
            await asyncio.Future()
    finally:
        broadcaster.cancel()
        session.stop()


def main() -> None:
    parser = argparse.ArgumentParser(description="Interactive PTY WebSocket bridge for Pixelorama")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=int(os.environ.get("PIXELORAMA_PTY_PORT", "18766")))
    parser.add_argument("--cwd", default=os.getcwd())
    parser.add_argument("--cols", type=int, default=100)
    parser.add_argument("--rows", type=int, default=28)
    args = parser.parse_args()
    try:
        asyncio.run(serve(args.host, args.port, args.cwd, args.cols, args.rows))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
