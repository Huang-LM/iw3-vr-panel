# Long-lived host for the iw3-desktop Local Viewer (2D -> 3D). Started by iw3-3d-host.bat,
# normally from the control panel.
#
# `python -m iw3.desktop` takes its settings from the command line, so every change used to mean
# closing it and starting it again (importing torch alone takes several seconds, and the 3D window
# was gone meanwhile). This host stays alive and follows a small JSON file instead:
#
#   iw3-3d-control.json  written by the panel: what should be running (the wanted state)
#   iw3-3d-status.json   written by this host: what is running (state, FPS, errors)
#
# - 3D strength, convergence, foreground scale and the frame-rate cap are applied to the running
#   pipeline at once.
# - Model, depth detail, capture source ... restart only the pipeline inside this process; the old
#   picture stays on screen until the new one is ready.
# - Turning 3D off closes the viewer and unloads the model, but keeps the process around for a
#   while ("idle") so that turning it on again does not pay for the imports a second time.
#
# The control file ("rev" is a counter the panel bumps on every write; the status echoes it):
#   { "rev": 12, "on": true, "model": "Distill_Any_B", "divergence": 1.4, "fps": 60,
#     "convergence": 1.0, "foreground_scale": 0.0,
#     "capture": "wc_cuda", "monitor": 1, "window": null | {"hwnd": 1234, "title": "..."},
#     "detail": "low|standard|high", "compile": false,
#     "viewer": null | {"screen": "\\\\.\\DISPLAY1"} | {"rect": [x, y, w, h]},
#     "extra": ["--convergence", "0.5"], "idle_exit_sec": 300, "quit": false }
#
# iw3 is used the way its own GUI uses it (create_parser / set_state_args / iw3_desktop_main, live
# changes through args under args_lock). Everything beyond that is an optional hook that is skipped
# when iw3's internals do not look as expected, at the price of a less smooth switch.
# IW3_HOST_NO_HOOKS=window,viewer,capture,frame_size,timing turns hooks off (to test exactly that).

import argparse
import ctypes
import gc
import json
import os
import sys
import threading
import time
import traceback
from collections import deque
from ctypes import wintypes

ROOT = os.path.dirname(os.path.abspath(__file__))
VIEWER_TITLE = "iw3-desktop: Local Viewer"

# iw3 arguments that never change: Local Viewer, native height up to 1440p, Full SBS stretched to
# the window (shown with a Half SBS 3D mode)
BASE_ARGS = ["--local-viewer", "--uncap-fps", "--fit-window", "--full-sbs", "--stream-height", "1440"]
# depth detail -> input resolution of the depth model (iw3's default is 392). The GPU work of the
# depth model follows the pixel count: measured about 0.65x at 294 and 1.6x at 518.
DETAIL_RESOLUTION = {"low": 294, "standard": None, "high": 518}

DEFAULTS = {
    "rev": 0,
    "on": False,
    "quit": False,
    "model": "Any_V2_S",
    "divergence": 1.0,
    "convergence": 1.0,  # screen plane: 1 = the nearest object (all behind the screen), 0 = the farthest
    "foreground_scale": 0.0,  # > 0: foreground deeper / background flatter, < 0 the other way
    "fps": 60,
    "capture": "wc_cuda",
    "monitor": 0,
    "window": None,
    "detail": "standard",
    "compile": False,
    "viewer": None,
    "extra": [],
    "idle_exit_sec": 300,
}


def log(*parts):
    print(time.strftime("[%H:%M:%S]"), *parts, flush=True)


# ---------------------------------------------------------------------------------------------
# Win32 helpers (ctypes; pywin32 is only used by iw3 itself)
# ---------------------------------------------------------------------------------------------
user32 = ctypes.WinDLL("user32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
dwmapi = ctypes.WinDLL("dwmapi", use_last_error=True)

GWL_STYLE = -16
WS_OVERLAPPEDWINDOW = 0x00CF0000
SWP_NOSIZE, SWP_NOMOVE, SWP_NOZORDER, SWP_NOACTIVATE, SWP_FRAMECHANGED = 0x1, 0x2, 0x4, 0x10, 0x20
DWMWA_EXTENDED_FRAME_BOUNDS = 9
MONITORINFOF_PRIMARY = 1
ERROR_ALREADY_EXISTS = 183


class MONITORINFOEXW(ctypes.Structure):
    _fields_ = [
        ("cbSize", wintypes.DWORD),
        ("rcMonitor", wintypes.RECT),
        ("rcWork", wintypes.RECT),
        ("dwFlags", wintypes.DWORD),
        ("szDevice", wintypes.WCHAR * 32),
    ]


MONITORENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HANDLE, wintypes.HDC, ctypes.POINTER(wintypes.RECT), wintypes.LPARAM)
WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

user32.IsWindow.argtypes = [wintypes.HWND]
user32.IsWindowVisible.argtypes = [wintypes.HWND]
user32.IsIconic.argtypes = [wintypes.HWND]
user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
user32.EnumWindows.argtypes = [WNDENUMPROC, wintypes.LPARAM]
user32.FindWindowW.argtypes = [wintypes.LPCWSTR, wintypes.LPCWSTR]
user32.FindWindowW.restype = wintypes.HWND
user32.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
user32.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.POINT)]
user32.GetWindowLongPtrW.argtypes = [wintypes.HWND, ctypes.c_int]
user32.GetWindowLongPtrW.restype = ctypes.c_ssize_t
user32.SetWindowLongPtrW.argtypes = [wintypes.HWND, ctypes.c_int, ctypes.c_ssize_t]
user32.SetWindowLongPtrW.restype = ctypes.c_ssize_t
user32.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]
user32.SetForegroundWindow.argtypes = [wintypes.HWND]
user32.EnumDisplayMonitors.argtypes = [wintypes.HDC, ctypes.POINTER(wintypes.RECT), MONITORENUMPROC, wintypes.LPARAM]
user32.GetMonitorInfoW.argtypes = [wintypes.HANDLE, ctypes.POINTER(MONITORINFOEXW)]
dwmapi.DwmGetWindowAttribute.argtypes = [wintypes.HWND, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD]
kernel32.CreateMutexW.argtypes = [ctypes.c_void_p, wintypes.BOOL, wintypes.LPCWSTR]
kernel32.CreateMutexW.restype = wintypes.HANDLE
kernel32.GetCurrentProcess.restype = wintypes.HANDLE
kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]


def window_title(hwnd):
    n = user32.GetWindowTextLengthW(hwnd)
    buf = ctypes.create_unicode_buffer(n + 1)
    user32.GetWindowTextW(hwnd, buf, n + 1)
    return buf.value


def visible_bounds(hwnd):
    """What Windows Graphics Capture returns for a window: its visible bounds, title bar and
    borders included, but not the invisible resize borders that GetWindowRect adds."""
    rect = wintypes.RECT()
    if dwmapi.DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, ctypes.byref(rect), ctypes.sizeof(rect)) != 0:
        if not user32.GetWindowRect(hwnd, ctypes.byref(rect)):
            return None
    return rect


def window_info(hwnd):
    """Title, capture crop and content size of a window, or None when it does not exist.
    crop is what to cut off the captured frame to keep the client area: (top, left, right, bottom)."""
    if not hwnd or not user32.IsWindow(hwnd):
        return None
    frame = visible_bounds(hwnd)
    client, origin = wintypes.RECT(), wintypes.POINT(0, 0)
    if frame is None or not user32.GetClientRect(hwnd, ctypes.byref(client)) or not user32.ClientToScreen(hwnd, ctypes.byref(origin)):
        return None
    crop = (
        max(0, origin.y - frame.top),
        max(0, origin.x - frame.left),
        max(0, frame.right - (origin.x + client.right)),
        max(0, frame.bottom - (origin.y + client.bottom)),
    )
    return {
        "hwnd": int(hwnd),
        "title": window_title(hwnd),
        "crop": crop,
        "size": (client.right - client.left, client.bottom - client.top),
        "minimized": bool(user32.IsIconic(hwnd)),
    }


def monitor_rect(device_name=None):
    """Bounds (x, y, w, h) in physical pixels of the monitor called e.g. \\\\.\\DISPLAY2, else the primary."""
    found = {}

    def callback(hmon, _hdc, _rect, _lparam):
        info = MONITORINFOEXW()
        info.cbSize = ctypes.sizeof(info)
        if user32.GetMonitorInfoW(hmon, ctypes.byref(info)):
            r = info.rcMonitor
            rect = (r.left, r.top, r.right - r.left, r.bottom - r.top)
            if info.dwFlags & MONITORINFOF_PRIMARY:
                found["primary"] = rect
            if device_name and info.szDevice.lower() == device_name.lower():
                found["named"] = rect
        return True

    user32.EnumDisplayMonitors(None, None, MONITORENUMPROC(callback), 0)
    return found.get("named") or found.get("primary")


def find_own_viewer(exclude=()):
    """The visible viewer window of this process (used when the window hook is not installed)."""
    result = []
    own = os.getpid()

    def callback(hwnd, _lparam):
        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if pid.value == own and hwnd not in exclude and user32.IsWindowVisible(hwnd) and window_title(hwnd) == VIEWER_TITLE:
            result.append(hwnd)
        return True

    user32.EnumWindows(WNDENUMPROC(callback), 0)
    return result[0] if result else 0


def place_window(hwnd, rect, insert_after=None, keep_z=False):
    """Drop caption and borders and cover rect (does not depend on keyboard focus, unlike F11).
    Z order: below insert_after, unchanged with keep_z, else on top."""
    flags = SWP_NOACTIVATE | (SWP_NOZORDER if keep_z else 0)
    if rect:
        x, y, w, h = rect
        style = user32.GetWindowLongPtrW(hwnd, GWL_STYLE) & ~WS_OVERLAPPEDWINDOW
        user32.SetWindowLongPtrW(hwnd, GWL_STYLE, style)
        user32.SetWindowPos(hwnd, insert_after, x, y, w, h, flags | SWP_FRAMECHANGED)
    elif not keep_z:
        user32.SetWindowPos(hwnd, insert_after, 0, 0, 0, 0, flags | SWP_NOMOVE | SWP_NOSIZE)


def hard_exit(code):
    """End this process at once. Not os._exit(): that runs ExitProcess with the GIL held, and a
    thread that ends at the same moment (torch has thread-local destructors that want the GIL,
    and runs them under the loader lock ExitProcess needs) deadlocks with it: the host stayed
    behind as a zombie that kept the next one from starting."""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.flush()
        except Exception:
            pass
    try:
        import multiprocessing

        for child in multiprocessing.active_children():  # the wc_mp capture process
            child.terminate()
    except Exception:
        pass
    kernel32.TerminateProcess(kernel32.GetCurrentProcess(), code & 0xFFFFFFFF)
    os._exit(code)


def trim_working_set():
    """Hand the physical memory back while idle (the pages return when they are touched again)."""
    try:
        psapi = ctypes.WinDLL("psapi")
        psapi.EmptyWorkingSet.argtypes = [wintypes.HANDLE]
        psapi.EmptyWorkingSet(kernel32.GetCurrentProcess())
    except Exception:
        pass


# ---------------------------------------------------------------------------------------------
# control / status files
# ---------------------------------------------------------------------------------------------
def normalize_control(raw):
    cfg = dict(DEFAULTS)
    for k in DEFAULTS:
        if k in raw and raw[k] is not None:
            cfg[k] = raw[k]
    cfg["rev"] = int(cfg["rev"])
    cfg["on"] = bool(cfg["on"])
    cfg["quit"] = bool(cfg["quit"])
    cfg["model"] = str(cfg["model"])
    cfg["divergence"] = max(0.0, min(10.0, float(cfg["divergence"])))
    cfg["convergence"] = max(0.0, min(1.0, float(cfg["convergence"])))
    cfg["foreground_scale"] = max(-3.0, min(3.0, float(cfg["foreground_scale"])))
    cfg["fps"] = max(1, min(240, int(cfg["fps"])))
    cfg["capture"] = str(cfg["capture"])
    cfg["monitor"] = int(cfg["monitor"])
    cfg["detail"] = cfg["detail"] if cfg["detail"] in DETAIL_RESOLUTION else "standard"
    cfg["compile"] = bool(cfg["compile"])
    cfg["extra"] = [str(a) for a in cfg["extra"]] if isinstance(cfg["extra"], list) else []
    cfg["idle_exit_sec"] = max(0, int(cfg["idle_exit_sec"]))
    win = cfg["window"]
    if isinstance(win, dict) and (win.get("hwnd") or win.get("title")):
        cfg["window"] = {"hwnd": int(win.get("hwnd") or 0), "title": str(win.get("title") or "")}
    else:
        cfg["window"] = None
    viewer = cfg["viewer"]
    if isinstance(viewer, dict) and isinstance(viewer.get("rect"), list) and len(viewer["rect"]) == 4:
        cfg["viewer"] = {"rect": [int(v) for v in viewer["rect"]]}
    elif isinstance(viewer, dict) and viewer.get("screen"):
        cfg["viewer"] = {"screen": str(viewer["screen"])}
    else:
        cfg["viewer"] = None
    return cfg


class ControlFile:
    def __init__(self, path):
        self.path = path
        self.signature = None

    def poll(self):
        """The new control dict when the file changed and could be read, else None."""
        try:
            st = os.stat(self.path)
        except OSError:
            return None
        signature = (st.st_mtime_ns, st.st_size)
        if signature == self.signature:
            return None
        try:
            with open(self.path, "r", encoding="utf-8-sig") as f:
                raw = json.load(f)
            cfg = normalize_control(raw)
        except (OSError, ValueError, TypeError, AttributeError):
            return None  # being written right now (or broken): try again on the next poll
        self.signature = signature
        return cfg


class StatusFile:
    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        self.data = {"pid": os.getpid(), "state": "starting", "rev": 0, "error": None, "notice": None}
        self.written = 0.0

    def update(self, **fields):
        with self.lock:
            self.data.update(fields)
            self._write()

    def heartbeat(self, max_age=1.0):
        with self.lock:
            if time.monotonic() - self.written >= max_age:
                self._write()

    def _write(self):
        self.data["time"] = round(time.time(), 2)
        tmp = self.path + ".tmp"
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(self.data, f, ensure_ascii=False)
            for _ in range(5):
                try:
                    os.replace(tmp, self.path)
                    break
                except PermissionError:  # the panel is reading it just now
                    time.sleep(0.01)
            self.written = time.monotonic()
        except OSError:
            pass


class StopHost(Exception):
    """A reason to give up that the panel can explain: code names it."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Session:
    """One run of the iw3 pipeline (a model, a capture source, a viewer window)."""

    def __init__(self, cfg, key, wininfo):
        self.cfg = cfg
        self.key = key
        self.wininfo = wininfo
        self.args = None
        self.stop_event = threading.Event()
        self.stop_reason = None  # "off" | "restart" | "closed" | "window_gone"
        self.stop_at = 0.0
        self.hwnd = 0  # viewer window, once it exists
        self.window = None  # its wx frame (window hook only)
        self.shown_at = 0.0  # when it was created
        self.viewer_stopping = False  # iw3 is closing the viewer itself (the pipeline has ended)
        self.running = False  # reported as running: the first picture is out
        self.busy_since = 0.0  # converting a frame right now (the first one may compile for a while)
        self.idle_since = time.monotonic()
        self.capture_thread = None
        self.last_frame = None
        self.frames = 0  # frames converted since the viewer window exists
        self.pending_key = None
        self.pending_count = 0

    def request_stop(self, reason):
        if self.stop_reason is None:
            self.stop_reason = reason
            self.stop_at = time.monotonic()
        self.stop_event.set()


class Host:
    def __init__(self, control_path, status_path):
        self.control = ControlFile(control_path)
        self.status = StatusFile(status_path)
        self.lock = threading.RLock()
        self.desired = None
        self.changed = threading.Event()
        self.session = None
        self.closed_rev = None  # control rev during which the viewer was closed by hand
        self.retired = []  # (wx window, hwnd): old viewers kept on screen while the next pipeline starts
        self.depth_model = None
        self.depth_key = None
        self.compiled_shape = None  # capture size / depth detail the compiled code was made for
        self.compile_failed = False  # torch.compile gave up once: off for the rest of this process
        self.parser = None
        self.proc_times = deque(maxlen=120)
        self.fps_at = 0.0
        self.pipelines = 0  # how many times a pipeline came up (the status shows it)
        self.hooks = {"window": False, "viewer": False, "capture": False, "frame_size": False, "timing": False}
        self.exit_code = 0
        self.wx = None
        self.DU = None

    # -- startup ------------------------------------------------------------------------------
    def load_iw3(self):
        import wx  # noqa: imported here so that the "starting" status is written before the slow imports
        from iw3.desktop import utils as DU

        self.wx = wx
        self.DU = DU
        DU.init_win32()  # per-monitor DPI aware: all window sizes below are physical pixels
        self.parser = DU.create_parser()
        try:
            # --compile: when a second frame size shows up, torch would recompile with dynamic
            # shapes, and that needs a C++ compiler ("cl is not found"). Compile every size on its
            # own instead; that only needs what the first size needed.
            import torch._dynamo

            torch._dynamo.config.automatic_dynamic_shapes = False
            if hasattr(torch._dynamo.config, "recompile_limit"):
                torch._dynamo.config.recompile_limit = max(32, torch._dynamo.config.recompile_limit)
        except Exception as e:
            log(f"torch.compile settings not applied: {e!r}")
        self.install_hooks()
        self.status.update(hooks=self.hooks)

    def install_hooks(self):
        wx, DU, host = self.wx, self.DU, self
        disabled = {n.strip() for n in os.environ.get("IW3_HOST_NO_HOOKS", "").split(",") if n.strip()}

        def hook(name, install):
            if name in disabled:
                return
            try:
                self.hooks[name] = bool(install())
            except Exception as e:
                log(f"hook '{name}' not installed: {e!r}")

        # viewer window: borderless on its monitor before it is shown; tell us when it is closed
        def window_hook():
            import iw3.desktop.local_viewer as LV

            class HostWindow(LV.LocalViewerWindow):
                def __init__(self, *args, **kwargs):
                    super().__init__(*args, **kwargs)
                    self._host_shown = False
                    self.Bind(wx.EVT_CLOSE, self._host_on_close)

                def _host_on_close(self, evt):
                    host.on_viewer_closed(self.GetHandle())
                    evt.Skip()

                def Show(self, show=True):
                    if not show or self._host_shown:
                        return super().Show(show)
                    self._host_shown = True
                    # placed now, shown with its first picture: a compiled model takes a while for
                    # the first frame, and the window would stay black meanwhile
                    if host.on_viewer_created(self.GetHandle(), self):
                        self.host_reveal(True)
                    return True

                def host_reveal(self, activate):
                    if activate:  # a new 3D window takes the keyboard focus like any new window
                        super().Show(True)
                        user32.SetForegroundWindow(self.GetHandle())
                    else:  # it replaces one: goes in below that one, the focus stays where it is
                        self.ShowWithoutActivating()

            LV.LocalViewerWindow = HostWindow
            return True

        # switching: keep the old viewer (its last frame) up until the new one has a picture
        def viewer_hook():
            base = DU.LocalViewer
            if base is None or not all(hasattr(base, n) for n in ("stop", "_start")):
                return False

            class HostViewer(base):
                def stop(self):
                    session = host.session
                    if session is not None:
                        session.viewer_stopping = True
                    if session is not None and session.stop_reason == "restart":
                        try:
                            with self.op_lock:
                                window, self.window = self.window, None
                            if window is not None:
                                host.retire(window)
                            return
                        except Exception as e:
                            log(f"could not keep the old viewer window: {e!r}")
                    super().stop()

            DU.LocalViewer = HostViewer
            return True

        # capture: remember the last frame. iw3 waits for the next *changed* frame, so on a still
        # picture nothing moves: not a new 3D strength, and not a request to stop.
        def capture_hook():
            hooked = 0
            for name in ("ScreenshotThreadWCCUDA", "ScreenshotProcess"):
                cls = getattr(DU, name, None)
                if cls is None or not all(hasattr(cls, n) for n in ("get_frame", "stop")):
                    continue

                def get_frame(self, _original=cls.get_frame):
                    frame = _original(self)
                    host.on_frame_captured(self, frame)
                    return frame

                def stop(self, _original=cls.stop):
                    # The wc_cuda thread looks at its stop flag only when a frame arrives, so on a
                    # still picture stop() waited out its 4 s timeout and the capture stayed alive.
                    capture = getattr(self, "_host_capture", None)
                    if capture is not None:
                        try:
                            capture.stop()
                        except Exception as e:
                            log(f"could not stop the capture: {e!r}")
                    return _original(self)

                cls.get_frame = get_frame
                cls.stop = stop
                hooked += 1
            try:
                import wc_cuda  # NVIDIA only

                class HostCapture(wc_cuda.WindowsCapture):
                    def __init__(self, *args, **kwargs):
                        super().__init__(*args, **kwargs)
                        threading.current_thread()._host_capture = self  # created on iw3's capture thread

                if hasattr(wc_cuda.WindowsCapture, "stop"):
                    wc_cuda.WindowsCapture = HostCapture
            except Exception as e:
                log(f"wc_cuda not hooked ({e!r}): stopping on a still picture takes a few seconds")
            return hooked > 0

        # frame size of a captured window: iw3 measures it with GetWindowRect, which includes the
        # invisible resize borders. The capture does not, so the frame got a black strip on the
        # right and at the bottom. The wc_mp backend also forgot the crop when sizing its buffer,
        # and then squeezed the padded picture into the frame.
        def frame_size_hook():
            import iw3.desktop.screenshot_process as SP

            original = DU.get_window_rect_by_title

            def captured_rect(title, cropped, *args, **kwargs):
                rect = original(title, *args, **kwargs)
                if rect is None:
                    return None
                hwnd = user32.FindWindowW(None, title)
                bounds = visible_bounds(hwnd) if hwnd else None
                if bounds is None or bounds.right <= bounds.left or bounds.bottom <= bounds.top:
                    return rect
                top = left = right = bottom = 0
                session = host.session
                if cropped and session is not None and session.wininfo:
                    top, left, right, bottom = session.wininfo["crop"]
                return {"left": bounds.left + left, "top": bounds.top + top,
                        "width": bounds.right - bounds.left - left - right, "height": bounds.bottom - bounds.top - top - bottom}

            # iw3.desktop.utils subtracts the crop itself; ScreenshotProcess (wc_mp) does not
            DU.get_window_rect_by_title = lambda title, *a, **k: captured_rect(title, False, *a, **k)
            if hasattr(SP, "get_window_rect_by_title"):
                SP.get_window_rect_by_title = lambda title, *a, **k: captured_rect(title, True, *a, **k)
            return True

        # time spent converting one frame (the FPS numbers of iw3 include waiting for a new frame)
        def timing_hook():
            original = DU.IW3U.process_image

            def process_image(*args, **kwargs):
                session = host.session
                if session is not None:
                    session.busy_since = time.monotonic()
                    if not session.hwnd and args:
                        args = (host.like_captured(args[0]),) + args[1:]
                    elif session.frames == 0 and getattr(session.args, "compile", False):
                        host.status.update(phase="compiling")  # the first frame compiles the model
                tick = time.perf_counter()
                try:
                    result = original(*args, **kwargs)
                finally:
                    if session is not None:
                        session.busy_since, session.idle_since = 0.0, time.monotonic()
                host.on_frame_processed(time.perf_counter() - tick)
                return result

            DU.IW3U.process_image = process_image
            return True

        hook("window", window_hook)
        hook("viewer", viewer_hook)
        hook("capture", capture_hook)
        hook("frame_size", frame_size_hook)
        hook("timing", timing_hook)

    # -- control ------------------------------------------------------------------------------
    def session_key(self, cfg, wininfo):
        """Everything that needs a new pipeline when it changes (the rest is applied live)."""
        if cfg["window"]:
            source = ("window", wininfo["hwnd"], wininfo["size"], wininfo["crop"]) if wininfo else ("window", None)
        else:
            source = ("monitor", cfg["monitor"])
        return (cfg["model"], cfg["detail"], cfg["compile"], cfg["capture"], source, tuple(cfg["extra"]))

    def resolve_window(self, cfg):
        """Current state of the window to capture: by handle, else by the title the panel saw."""
        win = cfg["window"]
        if not win:
            return None
        info = window_info(win["hwnd"])
        if info is None and win["title"]:
            info = window_info(user32.FindWindowW(None, win["title"]))
        return info

    def poll_control(self):
        cfg = self.control.poll()
        if cfg is None:
            return
        with self.lock:
            self.desired = cfg
            self.follow(self.session, cfg)
        self.changed.set()

    def follow(self, session, cfg):
        """Bring a running session in line with the control file: live if possible."""
        if session is None or session.stop_reason is not None or cfg is session.cfg:
            return
        if cfg["quit"] or not cfg["on"]:
            session.request_stop("off")
        elif self.session_key(cfg, self.resolve_window(cfg)) != session.key:
            session.request_stop("restart")
        else:
            self.apply_live(session, cfg)

    def apply_live(self, session, cfg):
        old, session.cfg = session.cfg, cfg
        try:
            args = session.args
            with args.state["args_lock"]:
                args.stream_fps = cfg["fps"]
            looks = {k: cfg[k] for k in ("divergence", "convergence", "foreground_scale")}
            if any(looks[k] != old[k] for k in looks):
                # iw3's own helper, as its GUI uses it: also re-resolves the depth mapper for the
                # foreground scale and passes the convergence on to an auto-convergence model
                self.DU.update_runtime_stream_settings(args, looks)
        except Exception as e:
            log(f"live update failed ({e!r}): restarting the pipeline instead")
            session.request_stop("restart")
            return
        if session.hwnd and cfg["viewer"] != old["viewer"]:
            place_window(session.hwnd, self.viewer_rect(cfg["viewer"]), keep_z=True)
        if not session.running:
            return  # still starting: the status is written with the first picture
        if any(cfg[k] != old[k] for k in ("divergence", "convergence", "foreground_scale")):
            self.wake_capture(session)  # show the change on a paused picture too
        self.status.update(rev=cfg["rev"], **self.describe(cfg))

    # -- capture thread -----------------------------------------------------------------------
    def on_frame_captured(self, thread, frame):
        session = self.session
        if session is not None:
            session.capture_thread = thread
            if frame is not None:
                session.last_frame = frame

    def wake_capture(self, session, force=False):
        """Hand the last frame to the processing loop once more. With force, wake the loop even
        without a frame (it then ends, which is what a stop request wants)."""
        thread = session.capture_thread
        if thread is None or not all(hasattr(thread, n) for n in ("frame", "frame_lock", "frame_set_event")):
            return
        try:
            with thread.frame_lock:
                if thread.frame is None:
                    if session.last_frame is None and not force:
                        return
                    thread.frame = session.last_frame
                thread.frame_set_event.set()
        except Exception as e:
            log(f"could not wake the capture thread: {e!r}")

    # -- viewer window ------------------------------------------------------------------------
    def viewer_rect(self, viewer):
        if not viewer:
            return None
        if "rect" in viewer:
            return tuple(viewer["rect"])
        return monitor_rect(viewer.get("screen"))

    def on_viewer_created(self, hwnd, window=None):
        """A viewer window exists: place it (below the window it replaces, if any). Returns True
        when it is to be shown at once, False when reveal() shows it with its first picture."""
        session = self.session
        if session is None:
            return True
        session.hwnd = hwnd
        session.window = window
        session.shown_at = time.monotonic()
        rect = self.viewer_rect(session.cfg["viewer"])
        old = self.retired[-1][1] if self.retired else None
        if old and user32.IsWindow(old):
            place_window(hwnd, rect, insert_after=old)
        else:
            place_window(hwnd, rect)
        return window is None or not self.hooks["timing"]  # without it: no word of the first frame

    def mark_running(self, session):
        """The first picture of this pipeline is out (or it has nothing to show): report it."""
        if session.running:
            return
        session.running = True
        self.pipelines += 1
        self.status.update(state="running", phase=None, rev=session.cfg["rev"], pipelines=self.pipelines,
                           **self.describe(session.cfg))
        self.wx.CallAfter(self.reveal, session)

    def reveal(self, session):
        """Main thread: show the new viewer, then let the old one go."""
        window = session.window
        if window is not None:
            try:
                if not window.IsShown():
                    window.host_reveal(not self.retired)
            except Exception as e:  # destroyed meanwhile
                log(f"could not show the viewer: {e!r}")
        self.close_retired(delay_ms=300)  # the new window has drawn its first frame by then
        self.wx.CallLater(150, self.wake_capture, session)  # a still picture sends no new frame to draw

    def on_viewer_closed(self, hwnd):
        session = self.session
        if session is None or session.hwnd != hwnd or session.viewer_stopping:
            return  # not the running viewer, or iw3 closing it at the end of the pipeline
        session.request_stop("closed")  # closed by hand (Alt+F4, 停止3D投屏.bat)

    def retire(self, window):
        try:
            self.retired.append((window, window.GetHandle()))
        except Exception:
            pass

    def close_retired(self, delay_ms=0):
        def on_main():
            windows, self.retired = self.retired, []
            for window, _hwnd in windows:
                try:
                    window.Close()
                except Exception:
                    pass  # already destroyed

        if not self.retired:
            return
        if delay_ms:
            self.wx.CallAfter(lambda: self.wx.CallLater(delay_ms, on_main))
        else:
            self.wx.CallAfter(on_main)

    # -- numbers for the panel ----------------------------------------------------------------
    @staticmethod
    def like_captured(frame):
        """iw3's warm-up frame, as the capture would deliver it. Captured frames are made under
        torch.inference_mode(), the warm-up frame is not; torch.compile tells the two apart and
        compiled everything a second time when the first real frame came."""
        try:
            import torch

            if torch.is_tensor(frame) and not frame.is_inference():
                with torch.inference_mode():
                    return frame.clone()
        except Exception:
            pass
        return frame

    def on_frame_processed(self, seconds):
        session = self.session
        if session is None or not session.hwnd:
            return  # the warm-up frame of iw3 (it includes loading / compiling the model)
        session.frames += 1
        if session.frames > 1:
            self.proc_times.append(seconds)  # not the first one: with --compile it compiles
        self.mark_running(session)

    def on_fps(self, estimated, capture, output, screen_size):
        self.fps_at = time.monotonic()
        fields = {"fps_out": round(float(output), 1), "fps_src": round(float(capture), 1)}
        if self.proc_times:  # median: a frame that compiles again (new shape) must not skew it
            fields["proc_ms"] = round(1000 * sorted(self.proc_times)[len(self.proc_times) // 2], 1)
        try:
            fields["frame"] = [int(v) for v in screen_size[1]]
        except Exception:
            pass
        self.status.update(**fields)

    def describe(self, cfg):
        return {
            "model": cfg["model"],
            "divergence": cfg["divergence"],
            "convergence": cfg["convergence"],
            "foreground_scale": cfg["foreground_scale"],
            "fps_cap": cfg["fps"],
            "detail": cfg["detail"],
            "compile": cfg["compile"] and not self.compile_failed,
            "source": "window" if cfg["window"] else "monitor",
        }

    # -- watcher thread -----------------------------------------------------------------------
    def watch(self):
        last_window_check = 0.0
        while True:
            time.sleep(0.1)
            try:
                self.poll_control()
                now = time.monotonic()
                with self.lock:
                    session = self.session
                if session is not None and not self.hooks["window"]:
                    self.track_viewer(session)
                if session is not None and session.hwnd:
                    if not session.running and not session.busy_since and now - session.shown_at > 2.0:
                        self.mark_running(session)  # the source delivers nothing (minimized?)
                    if session.stop_reason is not None:
                        if not session.busy_since:
                            # A still picture delivers no frame that would let the loop see the
                            # request. (While a frame is converted - the first one may compile for
                            # a while - the loop gets to the request by itself.)
                            waited = now - max(session.stop_at, session.idle_since)
                            self.wake_capture(session, force=waited > 1.0)
                            if waited > (8.0 if self.hooks["timing"] else 120.0):
                                self.give_up(session)
                    elif session.cfg["window"] and now - last_window_check >= 0.5:
                        last_window_check = now
                        self.check_captured_window(session)
                    if session.running and now - self.fps_at > 2.5:
                        self.status.update(fps_out=0.0, fps_src=0.0)  # nothing changes on screen
                        self.fps_at = now
                self.status.heartbeat()
            except Exception:
                traceback.print_exc()

    def track_viewer(self, session):
        """Without the window hook: find the viewer once it is on screen, notice when it is gone."""
        if not session.hwnd:
            hwnd = find_own_viewer(exclude=[h for _w, h in self.retired])
            if hwnd:
                new = not self.retired
                self.on_viewer_created(hwnd)
                if new:
                    user32.SetForegroundWindow(hwnd)
        elif not user32.IsWindow(session.hwnd):
            self.on_viewer_closed(session.hwnd)

    def check_captured_window(self, session):
        """Follow the captured window: iw3 fixes the frame size when the capture starts."""
        info = window_info(session.wininfo["hwnd"])
        if info is None:
            session.request_stop("window_gone")
            return
        if info["minimized"]:
            return
        key = self.session_key(session.cfg, info)
        if key == session.key:
            session.pending_key = None
        elif key != session.pending_key:
            session.pending_key, session.pending_count = key, 1  # still being dragged
        else:
            session.pending_count += 1
            if session.pending_count >= 2:
                session.request_stop("restart")

    def give_up(self, session):
        """The pipeline ignores the request to stop: end the whole process, 3D must go off."""
        log("the pipeline did not stop, exiting")
        if session.stop_reason == "restart":
            self.status.update(state="error", error="the pipeline did not stop for the change", error_code="stuck")
            hard_exit(1)
        self.status.update(state="exited", fps_out=0.0, fps_src=0.0)
        hard_exit(0)

    # -- worker thread ------------------------------------------------------------------------
    def build_args(self, cfg, wininfo):
        argv = list(BASE_ARGS)
        argv += ["--stream-fps", str(cfg["fps"]), "--screenshot", cfg["capture"]]
        argv += ["--depth-model", cfg["model"], "--divergence", f"{cfg['divergence']:.2f}"]
        argv += ["--convergence", f"{cfg['convergence']:.2f}", "--foreground-scale", f"{cfg['foreground_scale']:.2f}"]
        resolution = DETAIL_RESOLUTION[cfg["detail"]]
        if resolution:
            argv += ["--resolution", str(resolution)]
        if cfg["detail"] == "high" and self.depth_aa_supported(cfg["model"]):
            argv += ["--depth-aa"]  # smoother depth edges (Depth Anything V2 models only)
        if cfg["compile"] and not self.compile_failed:
            argv += ["--compile"]
        if wininfo:
            top, left, right, bottom = wininfo["crop"]
            argv += ["--window-name", wininfo["title"]]
            argv += ["--crop-top", str(top), "--crop-left", str(left), "--crop-right", str(right), "--crop-bottom", str(bottom)]
        else:
            argv += ["--monitor-index", str(cfg["monitor"])]
        argv += cfg["extra"]
        try:
            return self.parser.parse_args(argv)
        except SystemExit:  # argparse has printed what is wrong (see the log)
            raise StopHost("bad_args", "iw3 did not accept the arguments: " + " ".join(argv)) from None

    def depth_aa_supported(self, model):
        try:
            return bool(self.DU.IW3U.is_depth_aa_supported(model))
        except Exception:
            return False

    @staticmethod
    def is_compile_error(error):
        seen = 0
        while error is not None and seen < 8:
            module = type(error).__module__ or ""
            if module.startswith(("torch._dynamo", "torch._inductor", "triton")):
                return True
            error, seen = error.__cause__ or error.__context__, seen + 1
        return False

    def reset_compiler(self):
        try:
            import torch._dynamo

            torch._dynamo.reset()
        except Exception as e:
            log(f"could not reset torch.compile: {e!r}")
        self.compiled_shape = None

    def unload_model(self):
        self.depth_model = None
        self.depth_key = None
        gc.collect()
        try:
            import torch

            if torch.cuda.is_available():
                torch.cuda.empty_cache()
        except Exception:
            pass

    def run_session(self, cfg, switching):
        """Run the pipeline until it is asked to stop. Returns the reason."""
        DU = self.DU
        wininfo = None
        if cfg["window"]:
            wininfo = self.resolve_window(cfg)
            if wininfo is None or not wininfo["title"]:
                raise StopHost("window_not_found", "the window to capture does not exist")
            if wininfo["minimized"]:
                raise StopHost("window_minimized", "the window to capture is minimized")
        session = Session(cfg, self.session_key(cfg, wininfo), wininfo)
        self.status.update(state="switching" if switching else "loading", rev=cfg["rev"], error=None, error_code=None,
                           notice=None, phase=None, download=None, fps_out=None, fps_src=None, proc_ms=None, frame=None,
                           **self.describe(cfg))
        log("session:", json.dumps({k: cfg[k] for k in ("rev", "model", "detail", "compile", "divergence", "convergence", "foreground_scale", "fps")}),
            f"window {wininfo['size'][0]}x{wininfo['size'][1]}" if wininfo else f"monitor {cfg['monitor']}")

        args = self.build_args(cfg, wininfo)
        if args.compile:
            # compiled code is made for one frame size: start afresh for another one, instead of
            # piling up variants until torch stops compiling
            shape = (wininfo["size"] if wininfo else ("monitor", cfg["monitor"]), cfg["detail"])
            if self.compiled_shape not in (None, shape):
                self.reset_compiler()
            self.compiled_shape = shape
        depth_key = (args.depth_model, args.resolution, tuple(args.gpu))
        if depth_key != self.depth_key:
            self.unload_model()  # free the old weights before the new ones are loaded
        DU.set_state_args(args, args_lock=threading.Lock(), fps_event=FpsSink(self), stop_event=session.stop_event,
                          depth_model=self.depth_model, tqdm_fn=lambda *a, **kw: DownloadProgress(self, **kw))
        session.args = args
        self.proc_times.clear()
        with self.lock:
            self.session = session
            self.follow(session, self.desired)  # the control file may have moved on meanwhile
        try:
            DU.iw3_desktop_main(args, init_wxapp=False)
        except Exception as e:
            reason = session.stop_reason
            if reason in ("off", "restart"):
                pass  # we asked for it: waking the loop without a frame ends it with an error
            elif args.compile and self.is_compile_error(e):
                # torch.compile is an extra: go on without it rather than lose the 3D picture
                traceback.print_exc()
                log("torch.compile failed: continuing without it")
                self.compile_failed = True
                self.reset_compiler()
                self.status.update(compile_failed=True)
                session.stop_reason = "restart"
            elif wininfo and window_info(wininfo["hwnd"]) is None:
                session.stop_reason = "window_gone"  # the capture ended with its window
            elif reason == "closed" and self.hooks["viewer"]:
                pass  # closed by hand while running (viewer_stopping rules out iw3's own close)
            else:
                raise
        finally:
            with self.lock:
                self.session = None
            model = args.state.get("depth_model")
            if model is not None and model.loaded():
                self.depth_model, self.depth_key = model, depth_key
        return session.stop_reason or "closed"  # no request of ours: the viewer window was closed

    def supervise(self):
        idle_since = None
        idle_rev = None
        switching = False
        while True:
            with self.lock:
                cfg = self.desired
            if cfg is not None and cfg["quit"]:
                break
            if cfg is None or not cfg["on"] or cfg["rev"] == self.closed_rev:
                rev = cfg["rev"] if cfg else 0
                if idle_since is None:
                    idle_since = time.monotonic()
                    idle_rev = None
                    switching = False
                    self.close_retired()
                    self.unload_model()  # give the video memory back
                    trim_working_set()
                    log("idle")
                if rev != idle_rev:
                    idle_rev = rev
                    self.status.update(state="idle", rev=rev, fps_out=0.0, fps_src=0.0)
                if time.monotonic() - idle_since >= (cfg["idle_exit_sec"] if cfg else 30):
                    break
                self.changed.wait(0.25)
                self.changed.clear()
                continue
            idle_since = None
            try:
                reason = self.run_session(cfg, switching)
            except StopHost as e:
                log("cannot start:", e.code, e)
                with self.lock:
                    self.closed_rev = self.desired["rev"]  # stay off until the panel says something new
                self.status.update(error=str(e), error_code=e.code)
                switching = False
                continue
            log("session ended:", reason)
            switching = reason == "restart"
            if reason in ("closed", "window_gone"):
                with self.lock:
                    self.closed_rev = self.desired["rev"]  # stay off until the panel says something new
                self.status.update(notice=reason)

    def run(self):
        wx = self.wx
        app = wx.App(False)
        keep_alive = wx.Frame(None)  # hidden: without a frame MainLoop() returns at once
        keep_alive.Hide()

        def worker():
            try:
                self.supervise()
                self.status.update(state="exited", fps_out=0.0, fps_src=0.0)
            except StopHost as e:
                log("stopped:", e.code, e)
                self.status.update(state="error", error=str(e), error_code=e.code)
                self.exit_code = 1
            except Exception as e:
                traceback.print_exc()
                self.status.update(state="error", error=f"{type(e).__name__}: {e}"[:500], error_code="exception")
                self.exit_code = 1
            finally:
                hard_exit(self.exit_code)  # from here: this thread must not get to end (see hard_exit)

        threading.Thread(target=self.watch, daemon=True, name="host-watch").start()
        wx.CallAfter(threading.Thread(target=worker, name="host-worker").start)
        app.MainLoop()


class DownloadProgress:
    """What iw3 reports a model download to (the role of TQDMGUI in iw3's GUI)."""

    def __init__(self, host, **kwargs):
        self.host = host
        self.name = str(kwargs.get("desc") or "")
        self.total = int(kwargs.get("total") or 0)
        self.done = 0
        self.at = 0.0
        self.report()

    def report(self):
        self.at = time.monotonic()
        self.host.status.update(download={"name": self.name, "done": self.done, "total": self.total})

    def update(self, n=1):
        self.done += n
        if time.monotonic() - self.at >= 0.25:
            self.report()

    def close(self):
        self.host.status.update(download=None)

    def __getattr__(self, name):  # anything else tqdm has: ignore
        return lambda *a, **k: None


class FpsSink:
    """What iw3 reports to instead of printing its FPS line (the role of FPSGUI in iw3's GUI)."""

    def __init__(self, host):
        self.host = host

    def set_url(self, url):
        pass

    def update(self, estimated_fps, screenshot_fps, streaming_fps, screen_size=None, *_more):
        self.host.on_fps(estimated_fps, screenshot_fps, streaming_fps, screen_size)


def main():
    parser = argparse.ArgumentParser(description="iw3 Local Viewer host driven by a control file")
    parser.add_argument("--control", default=os.path.join(ROOT, "iw3-3d-control.json"))
    parser.add_argument("--status", default=os.path.join(ROOT, "iw3-3d-status.json"))
    opts = parser.parse_args()

    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass

    # one host at a time: a second one would fight over the control file and the GPU
    mutex = kernel32.CreateMutexW(None, False, "Local\\iw3-3d-host")
    if mutex and ctypes.get_last_error() == ERROR_ALREADY_EXISTS:
        log("another host is already running")
        return 5

    host = Host(opts.control, opts.status)
    host.status.update(state="starting")
    try:
        host.poll_control()
        host.load_iw3()
        log("ready, hooks:", host.hooks)
        host.run()
    except Exception as e:
        traceback.print_exc()
        host.status.update(state="error", error=f"{type(e).__name__}: {e}"[:500], error_code="exception")
        host.exit_code = 1
    return host.exit_code


if __name__ == "__main__":
    hard_exit(main())
