#!/usr/bin/env python3
"""iPhone Air Mouse - Windows 수신 서버.

아이폰 앱이 Wi-Fi(UDP)로 보내는 명령을 받아 실제 마우스를 움직이고 클릭한다.
추가 설치 없이 파이썬 기본 기능(ctypes)으로 Windows SendInput API를 호출한다.

명령 형식 (UDP 패킷 1개 = 명령 1줄, 줄바꿈으로 여러 줄도 허용)
    HELLO        서버 찾기 (서버가 "AIRMOUSE <PC이름>" 으로 답장)
    P            연결 확인 (서버가 "PONG" 으로 답장)
    M dx dy      커서를 dx, dy 픽셀만큼 이동 (정수)
    D L|R|M      버튼 누름 (왼쪽/오른쪽/가운데)
    U L|R|M      버튼 뗌
    S n          휠 스크롤 (양수 = 위로, 120 = 한 칸)
    QUIT         서버 종료 (이 PC 안에서 보낸 것만 받음)

실행 옵션
    --install    로그인할 때 창 없이 자동 실행되도록 등록하고 바로 실행
    --uninstall  자동 실행 등록을 지우고 실행 중인 서버를 끔
"""

import argparse
import os
import socket
import sys
import time
from pathlib import Path

DEFAULT_PORT = 50505
MAX_MOVE = 2000  # 한 번에 움직일 수 있는 최대 픽셀 (이상한 값 방어)
MAX_SCROLL = 1200
HOLD_TIMEOUT = 3.0  # 버튼이 눌린 채로 이 시간 동안 신호가 없으면 자동으로 뗀다

RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"
RUN_NAME = "iPhoneAirMouse"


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


class QuitRequested(Exception):
    pass


class CommandHandler:
    """명령 한 줄을 해석해서 마우스 동작으로 바꾼다."""

    def __init__(self, mouse):
        self.mouse = mouse
        self.held = set()  # 눌려 있는 버튼 (중복 명령 무시, 종료 시 떼기 위해 기억)
        self.hello_reply = f"AIRMOUSE {socket.gethostname()}".encode("utf-8")

    def handle(self, line, local=False):
        """명령을 처리하고, 답장이 필요하면 bytes를 돌려준다."""
        parts = line.strip().split()
        if not parts:
            return None
        cmd, args = parts[0].upper(), parts[1:]
        try:
            if cmd == "P":
                return b"PONG"
            if cmd == "HELLO":
                return self.hello_reply
            if cmd == "QUIT" and local:
                raise QuitRequested
            if cmd == "M" and len(args) == 2:
                dx, dy = clamp(int(args[0]), MAX_MOVE), clamp(int(args[1]), MAX_MOVE)
                if dx or dy:
                    self.mouse.move(dx, dy)
            elif cmd in ("D", "U") and len(args) == 1:
                which = args[0].upper()
                down = cmd == "D"
                # 이미 그 상태면 무시 (앱이 안전하게 "U"를 두 번 보내도 괜찮도록)
                if which in WindowsMouse.BUTTON_FLAGS and down != (which in self.held):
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


# ---------------------------------------------------------------- 자동 실행 등록


def background_command(port):
    """창 없이 실행할 명령 (pythonw.exe가 있으면 그것을 사용)."""
    exe = Path(sys.executable)
    pythonw = exe.with_name("pythonw.exe")
    command = [str(pythonw if pythonw.exists() else exe), str(Path(__file__).resolve())]
    if port != DEFAULT_PORT:
        command += ["--port", str(port)]
    return command


def stop_running_server(port):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.sendto(b"QUIT", ("127.0.0.1", port))
    time.sleep(0.5)


def install(port):
    import subprocess
    import winreg

    command = background_command(port)
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
        winreg.SetValueEx(key, RUN_NAME, 0, winreg.REG_SZ, subprocess.list2cmdline(command))

    stop_running_server(port)  # 이전 버전이 돌고 있으면 끄고 새로 실행
    subprocess.Popen(
        command,
        creationflags=subprocess.DETACHED_PROCESS | subprocess.CREATE_NEW_PROCESS_GROUP,
        close_fds=True,
    )
    print("자동 실행을 등록했어요. 이제 Windows에 로그인하면 서버가 창 없이 켜져요.")
    print("지금도 백그라운드에서 실행 중이에요. 방화벽 창이 뜨면 '허용'을 눌러 주세요.")


def uninstall(port):
    import winreg

    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
            winreg.DeleteValue(key, RUN_NAME)
    except FileNotFoundError:
        pass
    stop_running_server(port)
    print("자동 실행을 해제하고 실행 중인 서버를 껐어요.")


# ---------------------------------------------------------------- 서버


def serve(port, dry_run):
    handler = CommandHandler(DryRunMouse() if dry_run else WindowsMouse())

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.bind(("0.0.0.0", port))
    except OSError:
        print(f"포트 {port}를 이미 쓰고 있어요. 서버가 이미 실행 중일 수 있어요.")
        print("(자동 실행을 등록했다면 uninstall_autostart.bat 으로 먼저 끄세요)")
        return
    sock.settimeout(1.0)

    print("=" * 44)
    print(" iPhone Air Mouse 서버 실행 중")
    print(f" PC 이름:  {socket.gethostname()}")
    print(f" 주소:     {local_ip()}  (포트 {port})")
    print(" 아이폰 앱을 켜면 자동으로 연결돼요.")
    if dry_run:
        print(" (테스트 모드: 마우스를 움직이지 않음)")
    print(" 종료: Ctrl + C")
    print("=" * 44, flush=True)

    last_client = None
    last_packet = time.monotonic()
    try:
        while True:
            try:
                data, addr = sock.recvfrom(1024)
            except socket.timeout:
                # 드래그 중에 연결이 끊기면 버튼이 눌린 채로 남지 않게 뗀다
                if handler.held and time.monotonic() - last_packet > HOLD_TIMEOUT:
                    handler.release_all()
                    print("신호가 끊겨서 눌려 있던 버튼을 뗐어요.", flush=True)
                continue
            except ConnectionResetError:
                # Windows는 답장 보낸 상대가 사라지면 다음 수신에서 이 오류를 낸다
                continue

            last_packet = time.monotonic()
            local = addr[0] == "127.0.0.1"
            lines = data.decode("utf-8", errors="ignore").splitlines()
            if addr != last_client and not local and any(l.strip() not in ("HELLO", "") for l in lines):
                print(f"아이폰 연결됨: {addr[0]}", flush=True)
                last_client = addr
            for line in lines:
                reply = handler.handle(line, local=local)
                if reply:
                    try:
                        sock.sendto(reply, addr)
                    except OSError:
                        pass
            if dry_run:
                sys.stdout.flush()
    except (KeyboardInterrupt, QuitRequested):
        print("\n종료합니다.")
    finally:
        handler.release_all()
        sock.close()


def main():
    # pythonw.exe(창 없음)로 실행하면 출력 대상이 없으므로 버린다
    if sys.stdout is None:
        sys.stdout = open(os.devnull, "w", encoding="utf-8")
    if sys.stderr is None:
        sys.stderr = sys.stdout

    parser = argparse.ArgumentParser(description="iPhone Air Mouse 수신 서버")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="UDP 포트 (기본 50505)")
    parser.add_argument("--dry-run", action="store_true", help="마우스를 움직이지 않고 출력만")
    parser.add_argument("--install", action="store_true", help="로그인 시 자동 실행 등록 후 바로 실행")
    parser.add_argument("--uninstall", action="store_true", help="자동 실행 해제 후 서버 종료")
    opts = parser.parse_args()

    if opts.install or opts.uninstall:
        if sys.platform != "win32":
            print("자동 실행 등록은 Windows에서만 할 수 있어요.")
            return
        (install if opts.install else uninstall)(opts.port)
        return

    serve(opts.port, dry_run=opts.dry_run or sys.platform != "win32")


if __name__ == "__main__":
    main()
