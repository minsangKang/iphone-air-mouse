#!/usr/bin/env python3
"""iPhone Air Mouse - Windows 수신 서버.

아이폰 앱이 Wi-Fi(UDP)로 보내는 명령을 받아 실제 마우스를 움직이고 클릭한다.
추가 설치 없이 파이썬 기본 기능(ctypes)으로 Windows SendInput API를 호출한다.

명령 형식 (UDP 패킷 1개 = 명령 1줄, 여러 줄도 허용)
    P            연결 확인 (서버가 "PONG" 으로 답장)
    M dx dy      커서를 dx, dy 픽셀만큼 이동 (정수)
    D L|R|M      버튼 누름 (왼쪽/오른쪽/가운데)
    U L|R|M      버튼 뗌
    S n          휠 스크롤 (양수 = 위로, 120 = 한 칸)
"""

import argparse
import socket
import sys

DEFAULT_PORT = 50505
MAX_MOVE = 2000  # 한 번에 움직일 수 있는 최대 픽셀 (이상한 값 방어)
MAX_SCROLL = 1200


class WindowsMouse:
    """Windows SendInput API로 마우스를 조작한다."""

    INPUT_MOUSE = 0
    MOVE = 0x0001
    WHEEL = 0x0800
    BUTTON_FLAGS = {
        "L": (0x0002, 0x0004),  # (누름, 뗌)
        "R": (0x0008, 0x0010),
        "M": (0x0020, 0x0040),
    }

    def __init__(self):
        import ctypes
        from ctypes import wintypes

        class MOUSEINPUT(ctypes.Structure):
            _fields_ = [
                ("dx", wintypes.LONG),
                ("dy", wintypes.LONG),
                ("mouseData", ctypes.c_int32),
                ("dwFlags", wintypes.DWORD),
                ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.c_size_t),
            ]

        class _INPUTUNION(ctypes.Union):
            _fields_ = [("mi", MOUSEINPUT)]

        class INPUT(ctypes.Structure):
            _fields_ = [("type", wintypes.DWORD), ("u", _INPUTUNION)]

        self._ctypes = ctypes
        self._MOUSEINPUT = MOUSEINPUT
        self._INPUT = INPUT
        self._send_input = ctypes.windll.user32.SendInput

    def _send(self, dx=0, dy=0, data=0, flags=0):
        mi = self._MOUSEINPUT(dx, dy, data, flags, 0, 0)
        inp = self._INPUT(self.INPUT_MOUSE)
        inp.u.mi = mi
        self._send_input(1, self._ctypes.byref(inp), self._ctypes.sizeof(inp))

    def move(self, dx, dy):
        self._send(dx=dx, dy=dy, flags=self.MOVE)

    def button(self, which, down):
        flag_down, flag_up = self.BUTTON_FLAGS[which]
        self._send(flags=flag_down if down else flag_up)

    def scroll(self, amount):
        self._send(data=amount, flags=self.WHEEL)


class DryRunMouse:
    """Windows가 아닐 때(테스트용) 동작 대신 화면에 출력만 한다."""

    def move(self, dx, dy):
        print(f"move {dx} {dy}")

    def button(self, which, down):
        print(f"button {which} {'down' if down else 'up'}")

    def scroll(self, amount):
        print(f"scroll {amount}")


def clamp(value, limit):
    return max(-limit, min(limit, value))


class CommandHandler:
    """명령 한 줄을 해석해서 마우스 동작으로 바꾼다."""

    def __init__(self, mouse):
        self.mouse = mouse
        self.held = set()  # 눌려 있는 버튼 (종료 시 떼기 위해 기억)

    def handle(self, line):
        """명령을 처리하고, 답장이 필요하면 bytes를 돌려준다."""
        parts = line.strip().split()
        if not parts:
            return None
        cmd, args = parts[0].upper(), parts[1:]
        try:
            if cmd == "P":
                return b"PONG"
            if cmd == "M" and len(args) == 2:
                dx, dy = clamp(int(args[0]), MAX_MOVE), clamp(int(args[1]), MAX_MOVE)
                if dx or dy:
                    self.mouse.move(dx, dy)
            elif cmd in ("D", "U") and len(args) == 1:
                which = args[0].upper()
                if which in WindowsMouse.BUTTON_FLAGS:
                    down = cmd == "D"
                    self.mouse.button(which, down)
                    (self.held.add if down else self.held.discard)(which)
            elif cmd == "S" and len(args) == 1:
                amount = clamp(int(args[0]), MAX_SCROLL)
                if amount:
                    self.mouse.scroll(amount)
        except ValueError:
            pass  # 숫자가 아닌 값은 무시
        return None

    def release_all(self):
        for which in list(self.held):
            self.mouse.button(which, False)
        self.held.clear()


def local_ip():
    """같은 Wi-Fi에서 아이폰이 접속할 이 PC의 IP를 찾는다 (실제 전송 없음)."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.connect(("10.255.255.255", 1))
            return s.getsockname()[0]
        except OSError:
            return "127.0.0.1"


def main():
    parser = argparse.ArgumentParser(description="iPhone Air Mouse 수신 서버")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="UDP 포트 (기본 50505)")
    parser.add_argument("--dry-run", action="store_true", help="마우스를 움직이지 않고 출력만")
    opts = parser.parse_args()

    dry_run = opts.dry_run or sys.platform != "win32"
    handler = CommandHandler(DryRunMouse() if dry_run else WindowsMouse())

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("0.0.0.0", opts.port))

    print("=" * 44)
    print(" iPhone Air Mouse 서버 실행 중")
    print(f" 아이폰 앱에 입력할 주소:  {local_ip()}")
    print(f" 포트:                    {opts.port}")
    if dry_run:
        print(" (테스트 모드: 마우스를 움직이지 않음)")
    print(" 종료: Ctrl + C")
    print("=" * 44, flush=True)

    last_client = None
    try:
        while True:
            data, addr = sock.recvfrom(1024)
            if addr != last_client:
                print(f"아이폰 연결됨: {addr[0]}", flush=True)
                last_client = addr
            for line in data.decode("utf-8", errors="ignore").splitlines():
                reply = handler.handle(line)
                if reply:
                    sock.sendto(reply, addr)
            if dry_run:
                sys.stdout.flush()
    except KeyboardInterrupt:
        print("\n종료합니다.")
    finally:
        handler.release_all()
        sock.close()


if __name__ == "__main__":
    main()
