"""Open a particular installed Pixure build in an offline, disposable profile."""
from __future__ import annotations

import argparse
import ctypes as C
from ctypes import wintypes as W
import os
from pathlib import Path
import subprocess
import time

U = C.WinDLL("user32", use_last_error=True)
U.FindWindowW.argtypes = [W.LPCWSTR, W.LPCWSTR]
U.FindWindowW.restype = W.HWND
U.PostMessageW.argtypes = [W.HWND, W.UINT, W.WPARAM, W.LPARAM]
U.GetWindowThreadProcessId.argtypes = [W.HWND, C.POINTER(W.DWORD)]
U.GetWindowTextW.argtypes = [W.HWND, W.LPWSTR, C.c_int]
CREATE_NO_WINDOW = subprocess.CREATE_NO_WINDOW
K = C.WinDLL("kernel32", use_last_error=True)
K.CreateToolhelp32Snapshot.argtypes = [W.DWORD, W.DWORD]
K.CreateToolhelp32Snapshot.restype = W.HANDLE
K.OpenProcess.argtypes = [W.DWORD, W.BOOL, W.DWORD]
K.OpenProcess.restype = W.HANDLE
K.CloseHandle.argtypes = [W.HANDLE]
K.QueryFullProcessImageNameW.argtypes = [W.HANDLE, W.DWORD, W.LPWSTR, C.POINTER(W.DWORD)]


class ProcessEntry(C.Structure):
    _fields_ = [
        ("size", W.DWORD), ("uses", W.DWORD), ("pid", W.DWORD), ("heap", C.c_size_t),
        ("module", W.DWORD), ("threads", W.DWORD), ("parent", W.DWORD), ("priority", W.LONG),
        ("flags", W.DWORD), ("name", W.WCHAR * 260),
    ]


K.Process32FirstW.argtypes = K.Process32NextW.argtypes = [W.HANDLE, C.POINTER(ProcessEntry)]


def has_child(parent: int, expected: Path) -> bool:
    snapshot = K.CreateToolhelp32Snapshot(0x2, 0)
    if snapshot in (None, C.c_void_p(-1).value):
        return False
    try:
        step = ProcessEntry()
        step.size = C.sizeof(step)
        next_entry = K.Process32FirstW
        while next_entry(snapshot, C.byref(step)):
            next_entry = K.Process32NextW
            if step.parent != parent or step.name.lower() != "python.exe":
                continue
            handle = K.OpenProcess(0x1000, False, step.pid)
            if not handle:
                continue
            try:
                path = C.create_unicode_buffer(32768)
                length = W.DWORD(len(path))
                if K.QueryFullProcessImageNameW(handle, 0, path, C.byref(length)):
                    if os.path.normcase(path.value) == os.path.normcase(str(expected)):
                        return True
            finally:
                K.CloseHandle(handle)
    finally:
        K.CloseHandle(snapshot)
    return False


def smoke(executable: Path, version: str, python: Path | None, profile: Path):
    if U.FindWindowW("PixureGalleryWindow", None):
        raise RuntimeError("Close the current Pixure window before trying the isolated launch.")
    profile.mkdir()
    # Use no installed development tools or available Edge path, so even normal
    # first-page/auth requests cannot reach Pixiv. No bridge script override.
    windows = Path(os.environ["WINDIR"])
    env = os.environ.copy()
    for key in ("PIXURE_BRIDGE_SCRIPT", "PYTHONHOME", "PYTHONPATH", "VIRTUAL_ENV", "PIXURE_PYTHON"):
        env.pop(key, None)
    env.update(
        PATH=f"{windows / 'System32'};{windows}",
        USERPROFILE=str(profile),
        LOCALAPPDATA=str(profile),
        PROGRAMFILES=str(profile / "NoEdge"),
        IMAGE_ORGANIZER_HOME=str(profile / "ImageOrganizer"),
        PYTHONDONTWRITEBYTECODE="1",
    )
    env["PROGRAMFILES(X86)"] = str(profile / "NoEdge86")
    bundled = executable.parent / "runtime/python/python.exe"
    if python is not None and not bundled.is_file():
        env["PIXURE_PYTHON"] = str(python)
    expect_bundled = python is None
    if expect_bundled and not bundled.is_file():
        raise RuntimeError("Bundled mode requires the app-local interpreter.")
    expected = "Pixure " + version
    process = subprocess.Popen([str(executable)], env=env, cwd=executable.parent,
                               creationflags=CREATE_NO_WINDOW)
    owned = None
    try:
        deadline = time.monotonic() + 12
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError(f"Installed Pixure exited before opening: {process.returncode}")
            window = U.FindWindowW("PixureGalleryWindow", None)
            if window:
                owner = W.DWORD()
                U.GetWindowThreadProcessId(window, C.byref(owner))
                if owner.value == process.pid:
                    owned = window
                    break
            time.sleep(.10)
        if not owned:
            raise RuntimeError("No window from this installed Pixure process.")
        title = C.create_unicode_buffer(240)
        U.GetWindowTextW(owned, title, len(title))
        if title.value != expected:
            raise RuntimeError(f"Installed version {title.value!r} expected {expected!r}")
        time.sleep(.8)
        if process.poll() is not None:
            raise RuntimeError("Pixure exited shortly after opening.")
        if expect_bundled:
            deadline = time.monotonic() + 8
            while not has_child(process.pid, bundled):
                if time.monotonic() >= deadline:
                    raise RuntimeError("Pixure did not launch its bundled Python bridge.")
                time.sleep(.12)
            print(f"Started and displayed {title.value!r} using runtime/python/python.exe; no development PATH or Python override.")
        else:
            print(f"Started and displayed {title.value!r} with a development-tool-free PATH.")
    finally:
        if owned:
            U.PostMessageW(owned, 0x0010, 0, 0)
        try:
            process.wait(5)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(5)
            raise RuntimeError("The test window did not exit normally.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--python", type=Path, help="omit this to require app-local Python")
    parser.add_argument("--profile", type=Path, required=True, help="a new throwaway folder")
    args = parser.parse_args()
    smoke(args.app.resolve(strict=True), args.version, args.python.resolve(strict=True) if args.python else None, args.profile.absolute())
