#!/usr/bin/env python3
"""iPhone Air Mouse - PC 수신 서버 (Windows / macOS).

아이폰 앱이 Wi-Fi(UDP)로 보내는 명령을 받아 실제 마우스를 움직이고 클릭한다.
추가 설치 없이 파이썬 기본 기능(ctypes)으로 OS API를 호출한다.
    Windows: SendInput
    macOS:   Quartz 이벤트 (시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용 권한 필요)

명령 형식 (UDP 패킷 1개 = 명령 1줄, 줄바꿈으로 여러 줄도 허용)
    HELLO        서버 찾기 (서버가 "AIRMOUSE <PC이름>" 으로 답장)
    P            연결 확인 (서버가 "PONG" 으로 답장)
    M dx dy      커서를 dx, dy 픽셀만큼 이동 (정수)
    D L|R|M      버튼 누름 (왼쪽/오른쪽/가운데)
    U L|R|M      버튼 뗌
    S n          휠 스크롤 (양수 = 위로, 120 = 한 칸)
    Z n          n단계 확대(양수) / 축소(음수)
                 Windows: Ctrl + 휠 (포인터 아래 창) / macOS: ⌘+ / ⌘- (앞에 있는 창)
    T text       글자 입력 (한글 등 유니코드 그대로, T 뒤 한 칸 다음부터 줄 끝까지)
    K name [n]   특수 키 n번 (enter, newline = Shift+Enter, backspace)
    G D|U vk scan ext mods
                 게임박스 키 누름/뗌. vk = Windows 가상 키 코드, scan = 스캔 코드(0이면 서버가 계산),
                 ext = 확장 키 여부(0/1), mods = 함께 누를 키 (1 Ctrl, 2 Shift, 4 Alt, 8 Win 을 더한 값)
    A brightness n
                 화면 밝기를 n%만큼 조절 (Windows: 외부 모니터 DDC/CI + 노트북 화면)
    CAPTURE      PC 키보드에서 다음에 누르는 키를 감지해서 "CAPTURED vk scan ext mods 이름" 으로 답장
                 (실패 시 "CAPTURE_FAIL 이유"). CAPTURE_STOP 으로 취소
    QUIT         서버 종료 (이 PC 안에서 보낸 것만 받음)

실행 옵션
    --install    로그인할 때 창 없이 자동 실행되도록 등록하고 바로 실행
    --uninstall  자동 실행 등록을 지우고 실행 중인 서버를 끔
"""

import argparse
import math
import os
import socket
import sys
import threading
import time
from pathlib import Path

DEFAULT_PORT = 50505
MAX_MOVE = 2000  # 한 번에 움직일 수 있는 최대 픽셀 (이상한 값 방어)
MAX_SCROLL = 1200
MAX_ZOOM_STEPS = 10
MAX_KEY_REPEAT = 100
HOLD_TIMEOUT = 3.0  # 버튼이 눌린 채로 이 시간 동안 신호가 없으면 자동으로 뗀다
BUTTONS = ("L", "R", "M")
MOD_BITS = (1, 2, 4, 8)  # Ctrl, Shift, Alt, Win
MOD_NAMES = {1: "Ctrl", 2: "Shift", 4: "Alt", 8: "Win"}
CAPTURE_TIMEOUT = 20  # 초

RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"  # Windows 자동 실행
RUN_NAME = "iPhoneAirMouse"
LAUNCH_LABEL = "com.airmouse.server"  # macOS 자동 실행 (LaunchAgent)


class WindowsMouse:
    """Windows SendInput API로 마우스를 조작한다."""

    INPUT_MOUSE = 0
    INPUT_KEYBOARD = 1
    MOVE = 0x0001
    WHEEL = 0x0800
    KEY_UP = 0x0002
    KEY_UNICODE = 0x0004
    VK_CONTROL = 0x11
    KEYS = {"enter": 0x0D, "backspace": 0x08}
    VK_SHIFT = 0x10
    KEY_EXTENDED = 0x0001
    KEY_SCANCODE = 0x0008
    # 볼륨·미디어 키는 스캔 코드 없이 가상 키로 보내야 Windows가 처리한다
    MEDIA_VKS = range(0xA6, 0xB8)
    # 스캔 코드로 보낼 때 "확장 키" 표시가 필요한 키 (방향키, Home/End, Insert/Delete 등)
    EXTENDED_VKS = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E,
                    0x5B, 0x5C, 0x5D, 0x6F, 0x90, 0xA3, 0xA5}
    # 조합 키 비트 -> (가상 키, 스캔 코드, 확장 키)
    MODIFIER_KEYS = {1: (0xA2, 0x1D, False), 2: (0xA0, 0x2A, False),
                     4: (0xA4, 0x38, False), 8: (0x5B, 0x5B, True)}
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

        class KEYBDINPUT(ctypes.Structure):
            _fields_ = [
                ("wVk", wintypes.WORD),
                ("wScan", wintypes.WORD),
                ("dwFlags", wintypes.DWORD),
                ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.c_size_t),
            ]

        class _INPUTUNION(ctypes.Union):
            _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT)]

        class INPUT(ctypes.Structure):
            _fields_ = [("type", wintypes.DWORD), ("u", _INPUTUNION)]

        self._ctypes = ctypes
        self._MOUSEINPUT = MOUSEINPUT
        self._KEYBDINPUT = KEYBDINPUT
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

    def _key(self, vk, up):
        inp = self._INPUT(self.INPUT_KEYBOARD)
        inp.u.ki = self._KEYBDINPUT(vk, 0, self.KEY_UP if up else 0, 0, 0)
        self._send_input(1, self._ctypes.byref(inp), self._ctypes.sizeof(inp))

    def type_text(self, text):
        # 유니코드로 보내면 PC의 한/영 상태나 자판 배열과 상관없이 글자 그대로 입력된다
        units = text.encode("utf-16-le")
        inputs = []
        for i in range(0, len(units), 2):
            code = int.from_bytes(units[i:i + 2], "little")
            for flags in (self.KEY_UNICODE, self.KEY_UNICODE | self.KEY_UP):
                inp = self._INPUT(self.INPUT_KEYBOARD)
                inp.u.ki = self._KEYBDINPUT(0, code, flags, 0, 0)
                inputs.append(inp)
        if inputs:
            array = (self._INPUT * len(inputs))(*inputs)
            self._send_input(len(inputs), array, self._ctypes.sizeof(self._INPUT))

    def press(self, name, count):
        # newline = Shift+Enter (채팅 앱에서 보내지 않고 줄만 바꿈)
        shift = name == "newline"
        vk = self.KEYS["enter" if shift else name]
        if shift:
            self._key(self.VK_SHIFT, up=False)
        try:
            for _ in range(count):
                self._key(vk, up=False)
                self._key(vk, up=True)
        finally:
            if shift:
                self._key(self.VK_SHIFT, up=True)

    def key(self, vk, scan, ext, down, mods=0):
        """게임박스 키. 게임(DirectInput)도 알아듣도록 가능하면 스캔 코드로 보낸다."""
        if not scan and vk not in self.MEDIA_VKS:
            scan = self._ctypes.windll.user32.MapVirtualKeyW(vk, 0)
            ext = vk in self.EXTENDED_VKS
        inp = self._INPUT(self.INPUT_KEYBOARD)
        up_flag = 0 if down else self.KEY_UP
        if scan and vk not in self.MEDIA_VKS:
            flags = self.KEY_SCANCODE | (self.KEY_EXTENDED if ext else 0) | up_flag
            inp.u.ki = self._KEYBDINPUT(0, scan, flags, 0, 0)
        else:
            inp.u.ki = self._KEYBDINPUT(vk, 0, up_flag, 0, 0)
        self._send_input(1, self._ctypes.byref(inp), self._ctypes.sizeof(inp))

    def modifier(self, bit, down, mods=0):
        vk, scan, ext = self.MODIFIER_KEYS[bit]
        self.key(vk, scan, ext, down)

    def brightness(self, delta):
        threading.Thread(target=windows_change_brightness, args=(delta,), daemon=True).start()

    def start_capture(self, on_done):
        if getattr(self, "_capture", None):
            self._capture.stop()
        self._capture = WindowsKeyCapture(on_done)
        self._capture.start()

    def stop_capture(self):
        if getattr(self, "_capture", None):
            self._capture.stop()
            self._capture = None

    def zoom(self, steps):
        # Ctrl을 누른 채 휠을 굴리면 대부분의 앱(브라우저, 오피스, 탐색기 등)이 확대/축소한다
        self._key(self.VK_CONTROL, up=False)
        try:
            for _ in range(abs(steps)):
                self.scroll(120 if steps > 0 else -120)
        finally:
            self._key(self.VK_CONTROL, up=True)


WINDOWS_KEY_NAMES = {
    0xAD: "음소거", 0xAE: "볼륨 작게", 0xAF: "볼륨 크게",
    0xB0: "다음 곡", 0xB1: "이전 곡", 0xB2: "정지", 0xB3: "재생/일시정지",
}
WINDOWS_MOD_VKS = {0x10: 2, 0xA0: 2, 0xA1: 2, 0x11: 1, 0xA2: 1, 0xA3: 1,
                   0x12: 4, 0xA4: 4, 0xA5: 4, 0x5B: 8, 0x5C: 8}


def windows_key_name(vk, scan, ext, mods):
    import ctypes

    name = WINDOWS_KEY_NAMES.get(vk)
    if not name:
        buf = ctypes.create_unicode_buffer(64)
        if ctypes.windll.user32.GetKeyNameTextW((scan << 16) | ((1 if ext else 0) << 24), buf, 64):
            name = buf.value
    name = name or VK_NAMES.get(vk) or f"키 {vk}"
    return " + ".join([MOD_NAMES[b] for b in MOD_BITS if mods & b] + [name])


class WindowsKeyCapture:
    """PC 키보드에서 다음에 누르는 키(조합)를 감지한다. 감지한 키는 앱으로 전달되지 않게 막는다."""

    WM_KEYDOWN, WM_KEYUP, WM_SYSKEYDOWN, WM_SYSKEYUP = 0x100, 0x101, 0x104, 0x105
    WM_QUIT, WM_TIMER = 0x12, 0x113
    LLKHF_INJECTED = 0x10

    def __init__(self, on_done):
        self.on_done = on_done  # on_done((vk, scan, ext, mods, 이름)) 또는 on_done(None)
        self.thread_id = None
        self.ready = threading.Event()

    def start(self):
        threading.Thread(target=self._run, daemon=True).start()
        self.ready.wait(2)

    def stop(self):
        if self.thread_id:
            import ctypes
            ctypes.windll.user32.PostThreadMessageW(self.thread_id, self.WM_QUIT, 0, 0)

    def _run(self):
        import ctypes
        from ctypes import wintypes

        user32 = ctypes.WinDLL("user32", use_last_error=True)
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        LRESULT = ctypes.c_ssize_t
        HOOKPROC = ctypes.WINFUNCTYPE(LRESULT, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM)

        class KBDLLHOOKSTRUCT(ctypes.Structure):
            _fields_ = [("vkCode", wintypes.DWORD), ("scanCode", wintypes.DWORD),
                        ("flags", wintypes.DWORD), ("time", wintypes.DWORD),
                        ("dwExtraInfo", ctypes.c_size_t)]

        user32.SetWindowsHookExW.argtypes = [ctypes.c_int, HOOKPROC, wintypes.HINSTANCE, wintypes.DWORD]
        user32.SetWindowsHookExW.restype = wintypes.HHOOK
        user32.CallNextHookEx.argtypes = [wintypes.HHOOK, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM]
        user32.CallNextHookEx.restype = LRESULT
        user32.UnhookWindowsHookEx.argtypes = [wintypes.HHOOK]
        user32.GetMessageW.argtypes = [ctypes.POINTER(wintypes.MSG), wintypes.HWND, wintypes.UINT, wintypes.UINT]
        user32.GetMessageW.restype = wintypes.BOOL
        user32.PostThreadMessageW.argtypes = [wintypes.DWORD, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
        user32.SetTimer.argtypes = [wintypes.HWND, ctypes.c_size_t, wintypes.UINT, ctypes.c_void_p]
        user32.SetTimer.restype = ctypes.c_size_t
        user32.GetAsyncKeyState.argtypes = [ctypes.c_int]
        user32.GetAsyncKeyState.restype = ctypes.c_short
        kernel32.GetModuleHandleW.argtypes = [wintypes.LPCWSTR]
        kernel32.GetModuleHandleW.restype = wintypes.HMODULE

        self.thread_id = kernel32.GetCurrentThreadId()
        state = {"result": None, "held": set(), "lone": None}

        def finish(result):
            state["result"] = result
            user32.PostThreadMessageW(self.thread_id, self.WM_QUIT, 0, 0)

        def proc(code, wparam, lparam):
            if code == 0 and state["result"] is None:
                kb = KBDLLHOOKSTRUCT.from_address(lparam)
                if not kb.flags & self.LLKHF_INJECTED:  # 서버가 보낸 입력은 무시
                    vk, scan, ext = kb.vkCode, kb.scanCode, bool(kb.flags & 1)
                    down = wparam in (self.WM_KEYDOWN, self.WM_SYSKEYDOWN)
                    up = wparam in (self.WM_KEYUP, self.WM_SYSKEYUP)
                    held = state["held"]
                    if vk in WINDOWS_MOD_VKS:
                        # Ctrl·Shift·Alt·Win은 그대로 통과. 하나만 눌렀다 떼면 그 키 자체를 감지
                        if down and vk not in held:
                            state["lone"] = (vk, scan, ext) if not held else None
                            held.add(vk)
                        elif up:
                            held.discard(vk)
                            lone = state["lone"]
                            if lone and lone[0] == vk and not held:
                                finish((vk, scan, ext, 0))
                    elif down:
                        mods = 0
                        for mod_vk, bit in WINDOWS_MOD_VKS.items():
                            if mod_vk in held or user32.GetAsyncKeyState(mod_vk) & 0x8000:
                                mods |= bit
                        finish((vk, scan, ext, mods))
                        return 1  # 감지한 키는 앱으로 보내지 않는다
            return user32.CallNextHookEx(None, code, wparam, lparam)

        callback = HOOKPROC(proc)  # 가비지 컬렉션 방지용으로 변수에 둔다
        hook = user32.SetWindowsHookExW(13, callback, kernel32.GetModuleHandleW(None), 0)  # WH_KEYBOARD_LL
        self.ready.set()
        if not hook:
            self.on_done(None)
            return
        user32.SetTimer(None, 0, CAPTURE_TIMEOUT * 1000, None)
        msg = wintypes.MSG()
        try:
            while user32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
                if msg.message == self.WM_TIMER:
                    break
        finally:
            user32.UnhookWindowsHookEx(hook)
        result = state["result"]
        if result:
            vk, scan, ext, mods = result
            self.on_done((vk, scan, ext, mods, windows_key_name(vk, scan, ext, mods)))
        else:
            self.on_done(None)


_brightness_lock = threading.Lock()


def windows_change_brightness(delta):
    """외부 모니터는 DDC/CI로, 노트북 화면은 WMI로 밝기를 바꾼다. (지원하지 않는 모니터는 그대로)"""
    with _brightness_lock:
        try:
            _ddc_change_brightness(delta)
        except Exception as error:  # 모니터마다 지원이 달라서 실패해도 서버는 계속 돈다
            print(f"DDC/CI 밝기 조절 실패: {error}", flush=True)
        try:
            import subprocess
            script = (
                "$m=Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction Stop;"
                f"$n=[Math]::Max(0,[Math]::Min(100,[int]$m[0].CurrentBrightness+({delta})));"
                "Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods |"
                " Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{Timeout=0;Brightness=[byte]$n} | Out-Null"
            )
            subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
                           capture_output=True, timeout=10, creationflags=0x08000000)  # 창 숨김
        except Exception:
            pass


def _ddc_change_brightness(delta):
    import ctypes
    from ctypes import wintypes

    user32 = ctypes.windll.user32
    dxva2 = ctypes.WinDLL("dxva2")

    class PHYSICAL_MONITOR(ctypes.Structure):
        _fields_ = [("handle", wintypes.HANDLE), ("description", wintypes.WCHAR * 128)]

    MONITORENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HMONITOR, wintypes.HDC,
                                         ctypes.c_void_p, wintypes.LPARAM)
    user32.EnumDisplayMonitors.argtypes = [wintypes.HDC, ctypes.c_void_p, MONITORENUMPROC, wintypes.LPARAM]
    dxva2.GetNumberOfPhysicalMonitorsFromHMONITOR.argtypes = [wintypes.HMONITOR, ctypes.POINTER(wintypes.DWORD)]
    dxva2.GetPhysicalMonitorsFromHMONITOR.argtypes = [
        wintypes.HMONITOR, wintypes.DWORD, ctypes.POINTER(PHYSICAL_MONITOR)]
    dxva2.GetVCPFeatureAndVCPFeatureReply.argtypes = [
        wintypes.HANDLE, wintypes.BYTE, ctypes.c_void_p,
        ctypes.POINTER(wintypes.DWORD), ctypes.POINTER(wintypes.DWORD)]
    dxva2.SetVCPFeature.argtypes = [wintypes.HANDLE, wintypes.BYTE, wintypes.DWORD]
    dxva2.DestroyPhysicalMonitors.argtypes = [wintypes.DWORD, ctypes.POINTER(PHYSICAL_MONITOR)]

    monitors = []

    def collect(hmonitor, hdc, rect, data):
        monitors.append(hmonitor)
        return True

    user32.EnumDisplayMonitors(None, None, MONITORENUMPROC(collect), 0)
    for hmonitor in monitors:
        count = wintypes.DWORD()
        if not dxva2.GetNumberOfPhysicalMonitorsFromHMONITOR(hmonitor, ctypes.byref(count)) or not count.value:
            continue
        physical = (PHYSICAL_MONITOR * count.value)()
        if not dxva2.GetPhysicalMonitorsFromHMONITOR(hmonitor, count.value, physical):
            continue
        try:
            for monitor in physical:
                current, maximum = wintypes.DWORD(), wintypes.DWORD()
                if dxva2.GetVCPFeatureAndVCPFeatureReply(monitor.handle, 0x10, None,
                                                         ctypes.byref(current), ctypes.byref(maximum)):
                    step = round(maximum.value * delta / 100) or (1 if delta > 0 else -1)
                    value = max(0, min(maximum.value, current.value + step))
                    dxva2.SetVCPFeature(monitor.handle, 0x10, value)
        finally:
            dxva2.DestroyPhysicalMonitors(count.value, physical)


class MacMouse:
    """macOS Quartz 이벤트로 마우스를 조작한다."""

    # 버튼별 (누름, 뗌, 누른 채 이동) 이벤트 종류와 CGMouseButton 번호
    EVENTS = {
        "L": (1, 2, 6, 0),
        "R": (3, 4, 7, 1),
        "M": (25, 26, 27, 2),
    }
    MOUSE_MOVED = 5
    HID_EVENT_TAP = 0
    FIELD_CLICK_STATE = 1  # 더블클릭으로 인식시키려면 이 값을 2로 보내야 한다
    FIELD_DELTA_X = 4
    FIELD_DELTA_Y = 5
    SCROLL_UNIT_PIXEL = 0
    PIXELS_PER_NOTCH = 40  # 휠 한 칸(120)을 몇 픽셀 스크롤로 바꿀지
    DOUBLE_CLICK_TIME = 0.5
    DOUBLE_CLICK_DISTANCE = 5
    KEY_EQUAL, KEY_MINUS = 24, 27  # ⌘= 확대, ⌘- 축소
    KEY_COMMAND = 55
    KEYS = {"enter": 36, "backspace": 51}
    KEY_SHIFT = 56
    FLAG_SHIFT = 0x00020000
    # 조합 키 비트 -> (macOS 키 코드, 플래그). Windows 키는 ⌘로 바꾼다
    MODIFIERS = {1: (59, 0x00040000), 2: (56, 0x00020000), 4: (58, 0x00080000), 8: (55, 0x00100000)}
    FLAG_COMMAND = 0x00100000

    def __init__(self):
        import ctypes
        import ctypes.util

        c_void_p, c_uint32 = ctypes.c_void_p, ctypes.c_uint32

        class CGPoint(ctypes.Structure):
            _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

        class CGSize(ctypes.Structure):
            _fields_ = [("width", ctypes.c_double), ("height", ctypes.c_double)]

        class CGRect(ctypes.Structure):
            _fields_ = [("origin", CGPoint), ("size", CGSize)]

        def load(name):
            return ctypes.CDLL(ctypes.util.find_library(name)
                               or f"/System/Library/Frameworks/{name}.framework/{name}")

        cg, cf = load("CoreGraphics"), load("CoreFoundation")
        cg.CGEventCreate.argtypes = [c_void_p]
        cg.CGEventCreate.restype = c_void_p
        cg.CGEventGetLocation.argtypes = [c_void_p]
        cg.CGEventGetLocation.restype = CGPoint
        cg.CGEventCreateMouseEvent.argtypes = [c_void_p, c_uint32, CGPoint, c_uint32]
        cg.CGEventCreateMouseEvent.restype = c_void_p
        # 가변 인자 버전(CGEventCreateScrollWheelEvent)은 ctypes로 부르면 Apple 칩에서 값이 깨져서 2를 쓴다
        cg.CGEventCreateScrollWheelEvent2.argtypes = [
            c_void_p, c_uint32, c_uint32, ctypes.c_int32, ctypes.c_int32, ctypes.c_int32]
        cg.CGEventCreateScrollWheelEvent2.restype = c_void_p
        cg.CGEventSetIntegerValueField.argtypes = [c_void_p, c_uint32, ctypes.c_int64]
        cg.CGEventSetIntegerValueField.restype = None
        cg.CGEventCreateKeyboardEvent.argtypes = [c_void_p, ctypes.c_uint16, ctypes.c_bool]
        cg.CGEventCreateKeyboardEvent.restype = c_void_p
        cg.CGEventSetFlags.argtypes = [c_void_p, ctypes.c_uint64]
        cg.CGEventSetFlags.restype = None
        cg.CGEventKeyboardSetUnicodeString.argtypes = [
            c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_uint16)]
        cg.CGEventKeyboardSetUnicodeString.restype = None
        cg.CGEventPost.argtypes = [c_uint32, c_void_p]
        cg.CGEventPost.restype = None
        cg.CGGetDisplaysWithPoint.argtypes = [
            CGPoint, c_uint32, ctypes.POINTER(c_uint32), ctypes.POINTER(c_uint32)]
        cg.CGGetDisplaysWithPoint.restype = ctypes.c_int32
        cg.CGDisplayBounds.argtypes = [c_uint32]
        cg.CGDisplayBounds.restype = CGRect
        cg.CGMainDisplayID.restype = c_uint32
        cf.CFRelease.argtypes = [c_void_p]
        cf.CFRelease.restype = None

        self._ctypes, self._cg, self._cf, self._CGPoint = ctypes, cg, cf, CGPoint
        self.held = set()
        self._click_state = 1
        self._last_click = None  # (버튼, 시각, x, y)
        self._scroll_remain = 0.0

    # ---- 내부 도우미

    def _location(self):
        event = self._cg.CGEventCreate(None)
        point = self._cg.CGEventGetLocation(event)
        self._cf.CFRelease(event)
        return point.x, point.y

    def _display_at(self, x, y):
        ids = (self._ctypes.c_uint32 * 1)()
        count = self._ctypes.c_uint32(0)
        self._cg.CGGetDisplaysWithPoint(self._CGPoint(x, y), 1, ids, self._ctypes.byref(count))
        return ids[0] if count.value else None

    def _keep_on_screen(self, x, y, current_display):
        """모니터 밖으로 나가면 지금 모니터의 가장자리에 멈춘다. (다른 모니터로는 넘어갈 수 있음)"""
        if self._display_at(x, y) is not None:
            return x, y
        b = self._cg.CGDisplayBounds(current_display)
        x = min(max(x, b.origin.x), b.origin.x + b.size.width - 1)
        y = min(max(y, b.origin.y), b.origin.y + b.size.height - 1)
        return x, y

    def _post(self, event_type, x, y, button, fields=()):
        event = self._cg.CGEventCreateMouseEvent(None, event_type, self._CGPoint(x, y), button)
        for field, value in fields:
            self._cg.CGEventSetIntegerValueField(event, field, value)
        self._cg.CGEventPost(self.HID_EVENT_TAP, event)
        self._cf.CFRelease(event)

    # ---- 마우스 동작

    def move(self, dx, dy):
        x, y = self._location()
        display = self._display_at(x, y)
        if display is None:
            display = self._cg.CGMainDisplayID()
        nx, ny = self._keep_on_screen(x + dx, y + dy, display)

        # 버튼을 누른 채 움직이면 "끌기" 이벤트로 보내야 드래그가 된다
        held = next((b for b in BUTTONS if b in self.held), None)
        event_type, button = (self.EVENTS[held][2], self.EVENTS[held][3]) if held else (self.MOUSE_MOVED, 0)
        self._post(event_type, nx, ny, button,
                   fields=((self.FIELD_DELTA_X, dx), (self.FIELD_DELTA_Y, dy)))

    def button(self, which, down):
        down_type, up_type, _, button = self.EVENTS[which]
        x, y = self._location()
        if down:
            now = time.monotonic()
            last = self._last_click
            if (last and last[0] == which and now - last[1] < self.DOUBLE_CLICK_TIME
                    and math.hypot(x - last[2], y - last[3]) < self.DOUBLE_CLICK_DISTANCE):
                self._click_state += 1
            else:
                self._click_state = 1
            self._last_click = (which, now, x, y)
            self.held.add(which)
        else:
            self.held.discard(which)
        self._post(down_type if down else up_type, x, y, button,
                   fields=((self.FIELD_CLICK_STATE, self._click_state),))

    def scroll(self, amount):
        self._scroll_remain += amount * self.PIXELS_PER_NOTCH / 120
        pixels = int(self._scroll_remain)
        self._scroll_remain -= pixels
        if not pixels:
            return
        event = self._cg.CGEventCreateScrollWheelEvent2(None, self.SCROLL_UNIT_PIXEL, 1, pixels, 0, 0)
        self._cg.CGEventPost(self.HID_EVENT_TAP, event)
        self._cf.CFRelease(event)

    def _key(self, keycode, down, flags):
        event = self._cg.CGEventCreateKeyboardEvent(None, keycode, down)
        self._cg.CGEventSetFlags(event, flags)
        self._cg.CGEventPost(self.HID_EVENT_TAP, event)
        self._cf.CFRelease(event)

    def type_text(self, text):
        # 글자마다 유니코드 문자열을 실은 키 이벤트를 보낸다 (자판 배열과 상관없이 그 글자가 입력됨)
        ctypes = self._ctypes
        for ch in text:
            units = ch.encode("utf-16-le")
            chars = (ctypes.c_uint16 * (len(units) // 2)).from_buffer_copy(units)
            for down in (True, False):
                event = self._cg.CGEventCreateKeyboardEvent(None, 0, down)
                self._cg.CGEventSetFlags(event, 0)
                self._cg.CGEventKeyboardSetUnicodeString(event, len(chars), chars)
                self._cg.CGEventPost(self.HID_EVENT_TAP, event)
                self._cf.CFRelease(event)

    def press(self, name, count):
        # newline = Shift+Enter. ⌘ 확대와 마찬가지로 Shift 키 자체도 눌렀다 떼야 눌린 채로 남지 않는다
        shift = name == "newline"
        code = self.KEYS["enter" if shift else name]
        flags = self.FLAG_SHIFT if shift else 0
        if shift:
            self._key(self.KEY_SHIFT, True, flags)
        try:
            for _ in range(count):
                self._key(code, True, flags)
                self._key(code, False, flags)
        finally:
            if shift:
                self._key(self.KEY_SHIFT, False, 0)

    def _mac_flags(self, mods):
        flags = 0
        for bit, (_, flag) in self.MODIFIERS.items():
            if mods & bit:
                flags |= flag
        return flags

    def key(self, vk, scan, ext, down, mods=0):
        code = VK_TO_MAC.get(vk)
        if code is not None:
            self._key(code, down, self._mac_flags(mods))

    def modifier(self, bit, down, mods=0):
        self._key(self.MODIFIERS[bit][0], down, self._mac_flags(mods))

    def brightness(self, delta):
        print("macOS에서는 밝기 조절을 지원하지 않아요.", flush=True)

    def start_capture(self, on_done):
        if getattr(self, "_capture", None):
            self._capture.stop()
        self._capture = MacKeyCapture(on_done)
        self._capture.start()

    def stop_capture(self):
        if getattr(self, "_capture", None):
            self._capture.stop()
            self._capture = None

    def zoom(self, steps):
        # 트랙패드 핀치 이벤트는 공개 API로 만들 수 없어서 확대/축소 단축키를 보낸다.
        # ⌘ 키 자체를 눌렀다 떼는 이벤트까지 보내야 한다. 빠뜨리면 macOS가 ⌘를 계속 누른 것으로 보고
        # 이후 클릭이 ⌘-클릭이 된다. (Dock 아이콘 클릭 시 Finder의 응용 프로그램 폴더가 열림)
        key = self.KEY_EQUAL if steps > 0 else self.KEY_MINUS
        self._key(self.KEY_COMMAND, True, self.FLAG_COMMAND)
        try:
            for _ in range(abs(steps)):
                self._key(key, True, self.FLAG_COMMAND)
                self._key(key, False, self.FLAG_COMMAND)
        finally:
            self._key(self.KEY_COMMAND, False, 0)


# Windows 가상 키 코드 -> macOS 키 코드 (게임박스 키를 Mac에서 쓸 때)
VK_TO_MAC = {
    **{0x41 + i: code for i, code in enumerate(
        [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6])},
    **{0x30 + i: code for i, code in enumerate([29, 18, 19, 20, 21, 23, 22, 26, 28, 25])},
    **{0x70 + i: code for i, code in enumerate([122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111])},
    0x25: 123, 0x26: 126, 0x27: 124, 0x28: 125,
    0x20: 49, 0x0D: 36, 0x1B: 53, 0x09: 48, 0x08: 51, 0x2E: 117,
    0x24: 115, 0x23: 119, 0x21: 116, 0x22: 121,
    0xBA: 41, 0xBB: 24, 0xBC: 43, 0xBD: 27, 0xBE: 47, 0xBF: 44, 0xC0: 50,
    0xDB: 33, 0xDC: 42, 0xDD: 30, 0xDE: 39,
    0x10: 56, 0xA0: 56, 0xA1: 60, 0x11: 59, 0xA2: 59, 0xA3: 62,
    0x12: 58, 0xA4: 58, 0xA5: 61, 0x5B: 55, 0x5C: 54,
}


MAC_TO_VK = {code: vk for vk, code in VK_TO_MAC.items()}
MAC_TO_VK.update({56: 0xA0, 60: 0xA1, 59: 0xA2, 62: 0xA3, 58: 0xA4, 61: 0xA5, 55: 0x5B, 54: 0x5C})
MAC_MOD_FLAGS = {1: 0x00040000, 2: 0x00020000, 4: 0x00080000, 8: 0x00100000}
MAC_MOD_NAMES = {1: "Ctrl", 2: "Shift", 4: "Option", 8: "Cmd"}
MAC_MOD_KEYCODES = {59: 1, 62: 1, 56: 2, 60: 2, 58: 4, 61: 4, 55: 8, 54: 8}

VK_NAMES = {
    **{0x41 + i: chr(0x41 + i) for i in range(26)},
    **{0x30 + i: str(i) for i in range(10)},
    **{0x70 + i: f"F{i + 1}" for i in range(12)},
    0x25: "←", 0x26: "↑", 0x27: "→", 0x28: "↓",
    0x20: "Space", 0x0D: "Enter", 0x1B: "Esc", 0x09: "Tab", 0x08: "Backspace", 0x2E: "Delete",
    0x24: "Home", 0x23: "End", 0x21: "Page Up", 0x22: "Page Down",
    0xBA: ";", 0xBB: "=", 0xBC: ",", 0xBD: "-", 0xBE: ".", 0xBF: "/", 0xC0: "`",
    0xDB: "[", 0xDC: "\\", 0xDD: "]", 0xDE: "'",
    0xA0: "Left Shift", 0xA1: "Right Shift", 0xA2: "Left Ctrl", 0xA3: "Right Ctrl",
    0xA4: "Left Alt", 0xA5: "Right Alt", 0x5B: "Win", 0x5C: "Right Win",
    **WINDOWS_KEY_NAMES,
}


class MacKeyCapture:
    """Mac 키보드에서 다음에 누르는 키(조합)를 감지한다. 손쉬운 사용 권한이 필요하다."""

    KEY_DOWN, KEY_UP, FLAGS_CHANGED = 10, 11, 12
    TAP_DISABLED = (0xFFFFFFFE, 0xFFFFFFFF)

    def __init__(self, on_done):
        self.on_done = on_done
        self.run_loop = None
        self.ready = threading.Event()

    def start(self):
        threading.Thread(target=self._run, daemon=True).start()
        self.ready.wait(2)

    def stop(self):
        if self.run_loop:
            import ctypes
            import ctypes.util
            cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))
            cf.CFRunLoopStop.argtypes = [ctypes.c_void_p]
            cf.CFRunLoopStop(self.run_loop)

    def _run(self):
        import ctypes
        import ctypes.util

        c_void_p, c_uint32 = ctypes.c_void_p, ctypes.c_uint32
        cg = ctypes.CDLL(ctypes.util.find_library("CoreGraphics"))
        cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))
        CALLBACK = ctypes.CFUNCTYPE(c_void_p, c_void_p, c_uint32, c_void_p, c_void_p)
        cg.CGEventTapCreate.argtypes = [c_uint32, c_uint32, c_uint32, ctypes.c_uint64, CALLBACK, c_void_p]
        cg.CGEventTapCreate.restype = c_void_p
        cg.CGEventTapEnable.argtypes = [c_void_p, ctypes.c_bool]
        cg.CGEventGetIntegerValueField.argtypes = [c_void_p, c_uint32]
        cg.CGEventGetIntegerValueField.restype = ctypes.c_int64
        cg.CGEventGetFlags.argtypes = [c_void_p]
        cg.CGEventGetFlags.restype = ctypes.c_uint64
        cf.CFMachPortCreateRunLoopSource.argtypes = [c_void_p, c_void_p, ctypes.c_long]
        cf.CFMachPortCreateRunLoopSource.restype = c_void_p
        cf.CFRunLoopGetCurrent.restype = c_void_p
        cf.CFRunLoopAddSource.argtypes = [c_void_p, c_void_p, c_void_p]
        cf.CFRunLoopRemoveSource.argtypes = [c_void_p, c_void_p, c_void_p]
        cf.CFRunLoopRunInMode.argtypes = [c_void_p, ctypes.c_double, ctypes.c_bool]
        cf.CFRunLoopStop.argtypes = [c_void_p]
        cf.CFMachPortInvalidate.argtypes = [c_void_p]
        cf.CFRelease.argtypes = [c_void_p]
        default_mode = c_void_p.in_dll(cf, "kCFRunLoopDefaultMode")

        state = {"result": None, "held": set(), "lone": None, "swallow": None, "tap": None}

        def mods_of(flags):
            return sum(bit for bit, flag in MAC_MOD_FLAGS.items() if flags & flag)

        def finish(result):
            state["result"] = result
            cf.CFRunLoopStop(self.run_loop)

        def callback(proxy, event_type, event, refcon):
            if event_type in self.TAP_DISABLED:  # 시스템이 탭을 껐으면 다시 켠다
                cg.CGEventTapEnable(state["tap"], True)
                return event
            code = cg.CGEventGetIntegerValueField(event, 9)
            if state["result"] is not None:
                return None if event_type == self.KEY_UP and code == state["swallow"] else event
            held = state["held"]
            if event_type == self.FLAGS_CHANGED and code in MAC_MOD_KEYCODES:
                bit = MAC_MOD_KEYCODES[code]
                if cg.CGEventGetFlags(event) & MAC_MOD_FLAGS[bit] and code not in held:
                    state["lone"] = code if not held else None
                    held.add(code)
                elif code in held:
                    held.discard(code)
                    if state["lone"] == code and not held:
                        finish((MAC_TO_VK[code], 0, False, 0))
            elif event_type == self.KEY_DOWN and code in MAC_TO_VK:
                state["swallow"] = code
                finish((MAC_TO_VK[code], 0, False, mods_of(cg.CGEventGetFlags(event))))
                return None  # 감지한 키는 앱으로 보내지 않는다
            return event

        handler = CALLBACK(callback)  # 가비지 컬렉션 방지
        mask = (1 << self.KEY_DOWN) | (1 << self.KEY_UP) | (1 << self.FLAGS_CHANGED)
        tap = cg.CGEventTapCreate(1, 0, 0, mask, handler, None)  # 세션 탭, 맨 앞, 이벤트 차단 가능
        state["tap"] = tap
        if not tap:
            self.ready.set()
            self.on_done(None, "permission")
            return
        source = cf.CFMachPortCreateRunLoopSource(None, tap, 0)
        self.run_loop = cf.CFRunLoopGetCurrent()
        cf.CFRunLoopAddSource(self.run_loop, source, default_mode)
        cg.CGEventTapEnable(tap, True)
        self.ready.set()
        cf.CFRunLoopRunInMode(default_mode, CAPTURE_TIMEOUT, False)
        cg.CGEventTapEnable(tap, False)
        cf.CFRunLoopRemoveSource(self.run_loop, source, default_mode)
        cf.CFMachPortInvalidate(tap)
        cf.CFRelease(source)
        cf.CFRelease(tap)
        self.run_loop = None

        result = state["result"]
        if result:
            vk, scan, ext, mods = result
            name = " + ".join([MAC_MOD_NAMES[b] for b in MOD_BITS if mods & b] + [VK_NAMES.get(vk, f"키 {vk}")])
            self.on_done((vk, scan, ext, mods, name))
        else:
            self.on_done(None)


def mac_accessibility_granted(ask=True):
    """손쉬운 사용 권한이 있는지 확인하고, 없으면 macOS 권한 요청 창을 띄운다."""
    import ctypes
    import ctypes.util

    ax = ctypes.CDLL(ctypes.util.find_library("ApplicationServices"))
    ax.AXIsProcessTrusted.restype = ctypes.c_bool
    if ax.AXIsProcessTrusted():
        return True
    if ask:
        cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))
        cf.CFDictionaryCreate.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
                                          ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]
        cf.CFDictionaryCreate.restype = ctypes.c_void_p
        cf.CFRelease.argtypes = [ctypes.c_void_p]
        keys = (ctypes.c_void_p * 1)(ctypes.c_void_p.in_dll(ax, "kAXTrustedCheckOptionPrompt").value)
        values = (ctypes.c_void_p * 1)(ctypes.c_void_p.in_dll(cf, "kCFBooleanTrue").value)
        options = cf.CFDictionaryCreate(
            None, keys, values, 1,
            ctypes.addressof(ctypes.c_void_p.in_dll(cf, "kCFTypeDictionaryKeyCallBacks")),
            ctypes.addressof(ctypes.c_void_p.in_dll(cf, "kCFTypeDictionaryValueCallBacks")))
        ax.AXIsProcessTrustedWithOptions.argtypes = [ctypes.c_void_p]
        ax.AXIsProcessTrustedWithOptions.restype = ctypes.c_bool
        ax.AXIsProcessTrustedWithOptions(options)
        cf.CFRelease(options)
    return False


class DryRunMouse:
    """테스트용: 동작 대신 화면에 출력만 한다."""

    def move(self, dx, dy):
        print(f"move {dx} {dy}")

    def button(self, which, down):
        print(f"button {which} {'down' if down else 'up'}")

    def scroll(self, amount):
        print(f"scroll {amount}")

    def zoom(self, steps):
        print(f"zoom {steps}")

    def type_text(self, text):
        print(f"type {text!r}")

    def press(self, name, count):
        print(f"key {name} x{count}")

    def key(self, vk, scan, ext, down, mods=0):
        print(f"game key {vk} scan={scan} ext={int(ext)} {'down' if down else 'up'} mods={mods}")

    def modifier(self, bit, down, mods=0):
        print(f"modifier {MOD_NAMES[bit]} {'down' if down else 'up'}")

    def brightness(self, delta):
        print(f"brightness {delta:+d}")

    def start_capture(self, on_done):
        # 테스트용: 1.5초 뒤 Ctrl + F5 를 누른 것으로 친다
        print("capture start")
        threading.Timer(1.5, on_done, args=((0x74, 0x3F, False, 1, "Ctrl + F5"),)).start()

    def stop_capture(self):
        print("capture stop")


def clamp(value, limit):
    return max(-limit, min(limit, value))


class QuitRequested(Exception):
    pass


class CodeWatcher:
    """서버 파일이 바뀌면 알려 준다. (업데이트 후 자동 실행 중인 서버를 새 코드로 다시 켜기 위해)"""

    def __init__(self):
        self.path = Path(__file__).resolve()
        self.mtime = self._mtime()
        self.last_check = time.monotonic()
        self.pending = None

    def _mtime(self):
        try:
            return self.path.stat().st_mtime
        except OSError:
            return None

    def changed(self):
        """1초마다 확인. 저장이 끝나 1초 이상 그대로이고 문법 오류가 없을 때만 True."""
        now = time.monotonic()
        if now - self.last_check < 1:
            return False
        self.last_check = now
        mtime = self._mtime()
        if mtime is None or mtime == self.mtime:
            self.pending = None
            return False
        if mtime != self.pending:
            self.pending = mtime  # 아직 저장 중일 수 있으니 한 번 더 기다린다
            return False
        try:
            compile(self.path.read_text(encoding="utf-8"), str(self.path), "exec")
        except (SyntaxError, OSError, UnicodeDecodeError):
            self.mtime = mtime  # 고장 난 코드로는 다시 켜지 않는다
            return False
        return True


def restart_self():
    args = [sys.executable, str(Path(__file__).resolve()), *sys.argv[1:]]
    if sys.platform == "win32":
        args = [f'"{a}"' for a in args]  # Windows의 execv는 공백이 든 경로를 따옴표로 감싸야 한다
    os.execv(sys.executable, args)


class CommandHandler:
    """명령 한 줄을 해석해서 마우스 동작으로 바꾼다."""

    def __init__(self, mouse, send=None):
        self.mouse = mouse
        self.send = send  # send(bytes, addr): 나중에 따로 답장할 때 (키 감지 결과)
        self.held = set()  # 눌려 있는 버튼 (중복 명령 무시, 종료 시 떼기 위해 기억)
        self.game_keys = {}  # 눌려 있는 게임박스 키 (vk, scan, ext) -> 함께 누른 조합 키
        self.mod_count = {bit: 0 for bit in MOD_BITS}  # 조합 키를 몇 개의 버튼이 누르고 있는지
        self.hello_reply = f"AIRMOUSE {socket.gethostname()}".encode("utf-8")

    @property
    def anything_held(self):
        return bool(self.held or self.game_keys)

    def _active_mods(self):
        return sum(bit for bit, count in self.mod_count.items() if count)

    def game_down(self, vk, scan, ext, mods):
        key = (vk, scan, ext)
        if key in self.game_keys:
            return
        # 여러 버튼이 같은 조합 키(예: Ctrl)를 쓰면, 마지막 버튼을 뗄 때 조합 키를 뗀다
        for bit in MOD_BITS:
            if mods & bit:
                self.mod_count[bit] += 1
                if self.mod_count[bit] == 1:
                    self.mouse.modifier(bit, True, self._active_mods())
        self.game_keys[key] = mods
        self.mouse.key(vk, scan, ext, True, self._active_mods())

    def game_up(self, vk, scan, ext):
        mods = self.game_keys.pop((vk, scan, ext), None)
        if mods is None:
            return
        self.mouse.key(vk, scan, ext, False, self._active_mods())
        for bit in MOD_BITS:
            if mods & bit:
                self.mod_count[bit] -= 1
                if self.mod_count[bit] == 0:
                    self.mouse.modifier(bit, False, self._active_mods())

    def _capture_done(self, addr, result, reason="timeout"):
        if not self.send or not addr:
            return
        if result:
            vk, scan, ext, mods, name = result
            reply = f"CAPTURED {vk} {scan} {int(ext)} {mods} {name}"
        else:
            reply = f"CAPTURE_FAIL {reason}"
        try:
            self.send(reply.encode("utf-8"), addr)
        except OSError:
            pass

    def handle(self, line, local=False, addr=None):
        """명령을 처리하고, 답장이 필요하면 bytes를 돌려준다."""
        if line.startswith("T "):
            # 글자 입력은 공백도 내용이라 자르지 않는다
            if line[2:]:
                self.mouse.type_text(line[2:])
            return None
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
                if which in BUTTONS and down != (which in self.held):
                    self.mouse.button(which, down)
                    (self.held.add if down else self.held.discard)(which)
            elif cmd == "S" and len(args) == 1:
                amount = clamp(int(args[0]), MAX_SCROLL)
                if amount:
                    self.mouse.scroll(amount)
            elif cmd == "Z" and len(args) == 1:
                steps = clamp(int(args[0]), MAX_ZOOM_STEPS)
                if steps:
                    self.mouse.zoom(steps)
            elif cmd == "K" and len(args) in (1, 2):
                name = args[0].lower()
                count = max(1, min(int(args[1]) if len(args) == 2 else 1, MAX_KEY_REPEAT))
                if name in ("enter", "newline", "backspace"):
                    self.mouse.press(name, count)
            elif cmd == "G" and len(args) == 5:
                action = args[0].upper()
                vk, scan, ext, mods = (int(a) for a in args[1:])
                if 0 < vk < 256 and 0 <= scan < 512 and 0 <= mods < 16:
                    if action == "D":
                        self.game_down(vk, scan, bool(ext), mods)
                    elif action == "U":
                        self.game_up(vk, scan, bool(ext))
            elif cmd == "A" and len(args) == 2 and args[0].lower() == "brightness":
                delta = clamp(int(args[1]), 100)
                if delta:
                    self.mouse.brightness(delta)
            elif cmd == "CAPTURE":
                self.mouse.start_capture(
                    lambda result, reason="timeout": self._capture_done(addr, result, reason))
            elif cmd == "CAPTURE_STOP":
                self.mouse.stop_capture()
        except ValueError:
            pass  # 숫자가 아닌 값은 무시
        return None

    def release_all(self):
        for which in list(self.held):
            self.mouse.button(which, False)
        self.held.clear()
        for vk, scan, ext in list(self.game_keys):
            self.game_up(vk, scan, ext)


def local_ip():
    """같은 Wi-Fi에서 아이폰이 접속할 이 PC의 IP를 찾는다 (실제 전송 없음)."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.connect(("10.255.255.255", 1))
            return s.getsockname()[0]
        except OSError:
            return "127.0.0.1"


# ---------------------------------------------------------------- 자동 실행 등록


def server_command(port, executable):
    command = [str(executable), str(Path(__file__).resolve())]
    if port != DEFAULT_PORT:
        command += ["--port", str(port)]
    return command


def stop_running_server(port):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.sendto(b"QUIT", ("127.0.0.1", port))
    time.sleep(0.5)


def install_windows(port):
    import subprocess
    import winreg

    # pythonw.exe로 실행하면 검은 창이 뜨지 않는다
    exe = Path(sys.executable)
    pythonw = exe.with_name("pythonw.exe")
    command = server_command(port, pythonw if pythonw.exists() else exe)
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


def uninstall_windows(port):
    import winreg

    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
            winreg.DeleteValue(key, RUN_NAME)
    except FileNotFoundError:
        pass
    stop_running_server(port)
    print("자동 실행을 해제하고 실행 중인 서버를 껐어요.")


def mac_agent_path():
    return Path.home() / "Library" / "LaunchAgents" / f"{LAUNCH_LABEL}.plist"


def mac_unload_agent():
    import subprocess

    path = mac_agent_path()
    if path.exists():
        subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}", str(path)], capture_output=True)


def install_mac(port):
    import plistlib
    import subprocess

    mac_unload_agent()
    stop_running_server(port)  # 터미널에서 따로 켜 둔 서버가 있으면 끈다

    log = Path.home() / "Library" / "Logs" / "AirMouse.log"
    path = mac_agent_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        plistlib.dump({
            "Label": LAUNCH_LABEL,
            "ProgramArguments": server_command(port, sys.executable),
            "RunAtLoad": True,
            "KeepAlive": {"SuccessfulExit": False},  # 비정상 종료 시에만 다시 켬
            "EnvironmentVariables": {"PYTHONUNBUFFERED": "1"},
            "StandardOutPath": str(log),
            "StandardErrorPath": str(log),
        }, f)

    result = subprocess.run(["launchctl", "bootstrap", f"gui/{os.getuid()}", str(path)],
                            capture_output=True, text=True)
    if result.returncode != 0:
        print(f"자동 실행 등록에 실패했어요: {result.stderr.strip()}")
        return
    print("자동 실행을 등록했어요. 이제 Mac에 로그인하면 서버가 창 없이 켜져요.")
    print()
    print("처음이라면 '손쉬운 사용' 권한 창이 떠요.")
    print(f"  시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 '{Path(sys.executable).name}'을(를) 켜고,")
    print("  이 파일을 한 번 더 실행해 주세요. (권한은 서버를 다시 켜야 적용돼요)")
    print(f"  권한을 줄 파이썬 위치: {Path(sys.executable).resolve()}")
    print(f"로그: {log}")


def uninstall_mac(port):
    mac_unload_agent()
    mac_agent_path().unlink(missing_ok=True)
    stop_running_server(port)
    print("자동 실행을 해제하고 실행 중인 서버를 껐어요.")


# ---------------------------------------------------------------- 서버


def create_mouse(dry_run):
    if dry_run or sys.platform not in ("win32", "darwin"):
        return DryRunMouse(), True
    if sys.platform == "win32":
        return WindowsMouse(), False
    if not mac_accessibility_granted():
        print("! 손쉬운 사용 권한이 없어서 마우스를 움직일 수 없어요.")
        print("  시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서")
        print(f"  이 서버를 실행한 앱(터미널 또는 {Path(sys.executable).name})을 켠 뒤 서버를 다시 켜 주세요.")
    return MacMouse(), False


def serve(port, dry_run):
    mouse, dry_run = create_mouse(dry_run)
    handler = CommandHandler(mouse)

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.bind(("0.0.0.0", port))
    except OSError:
        print(f"포트 {port}를 이미 쓰고 있어요. 서버가 이미 실행 중일 수 있어요.")
        print("(자동 실행을 등록했다면 uninstall_autostart 파일로 먼저 끄세요)")
        return
    sock.settimeout(1.0)
    handler.send = sock.sendto  # 키 감지 결과처럼 나중에 따로 보내는 답장용

    print("=" * 44)
    print(" iPhone Air Mouse 서버 실행 중")
    print(f" PC 이름:  {socket.gethostname()}")
    print(f" 주소:     {local_ip()}  (포트 {port})")
    print(" 아이폰 앱을 켜면 자동으로 연결돼요.")
    if dry_run:
        print(" (테스트 모드: 마우스를 움직이지 않음)")
    print(" 종료: Ctrl + C")
    print("=" * 44, flush=True)

    clients = {}  # IP -> 마지막으로 신호를 받은 시각 (새로 연결될 때만 출력하기 위해)
    last_packet = time.monotonic()
    watcher = CodeWatcher()
    restart = False
    try:
        while True:
            if watcher.changed():
                print("서버 코드가 바뀌어서 새 코드로 다시 켭니다.", flush=True)
                restart = True
                break
            try:
                data, addr = sock.recvfrom(1024)
            except socket.timeout:
                # 드래그 중에 연결이 끊기면 버튼이 눌린 채로 남지 않게 뗀다
                if handler.anything_held and time.monotonic() - last_packet > HOLD_TIMEOUT:
                    handler.release_all()
                    print("신호가 끊겨서 눌려 있던 버튼을 뗐어요.", flush=True)
                continue
            except ConnectionResetError:
                # Windows는 답장 보낸 상대가 사라지면 다음 수신에서 이 오류를 낸다
                continue

            last_packet = time.monotonic()
            local = addr[0] == "127.0.0.1"
            lines = data.decode("utf-8", errors="ignore").splitlines()
            if not local and any(l.strip() not in ("HELLO", "") for l in lines):
                if last_packet - clients.get(addr[0], -1e9) > 10:
                    print(f"아이폰 연결됨: {addr[0]}", flush=True)
                clients[addr[0]] = last_packet
            for line in lines:
                reply = handler.handle(line, local=local, addr=addr)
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
    if restart:
        restart_self()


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
        actions = {
            "win32": (install_windows, uninstall_windows),
            "darwin": (install_mac, uninstall_mac),
        }.get(sys.platform)
        if not actions:
            print("자동 실행 등록은 Windows와 macOS에서만 할 수 있어요.")
            return
        actions[0 if opts.install else 1](opts.port)
        return

    serve(opts.port, dry_run=opts.dry_run)


if __name__ == "__main__":
    main()
