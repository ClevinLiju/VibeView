"""Drive VibeView for Windows from Python (3.8 or later, no packages needed).

    import vibeview
    vv = vibeview.VibeView()
    vv.load_smiles("CC(=O)Oc1ccccc1C(=O)O")
    print(vv.structure("xyz"))
    vv.screenshot("aspirin.png", width=1600)
    vv.run("measure 1 2")

or from a terminal:

    python vibeview.py status
    python vibeview.py run "select C; color C red"
    python vibeview.py --help

Turn on Edit > AI Agents... > "Allow AI agents to control VibeView" first. What a script may do is set there too
(View & build, Ask me or Full control), and what it asks for is shown in VibeView's console.

VibeView listens on a named pipe of this computer. Both ends prove that they know the token in
%APPDATA%\\VibeView\\agent-token; the token itself is never sent.
"""

import argparse
import base64
import ctypes
import hashlib
import hmac
import json
import os
import re
import secrets
import sys
import time

__all__ = ["VibeView", "VibeViewError"]


class VibeViewError(Exception):
    """VibeView refused or failed a request. `code` says why: not_allowed, not_found, cancelled, timeout, ..."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class _Pipe:
    """The client end of a named pipe, read without blocking so that a timeout or Ctrl+C is noticed."""

    def __init__(self, name):
        import msvcrt
        from ctypes import wintypes

        self._k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        self._k32.CreateFileW.restype = wintypes.HANDLE
        self._k32.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p,
                                          wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE]
        self._k32.PeekNamedPipe.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p,
                                            ctypes.POINTER(wintypes.DWORD), ctypes.c_void_p]
        self._k32.WaitNamedPipeW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD]
        self._dword = wintypes.DWORD
        # SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION: the other end may see who we are, but not act as us.
        flags = 0x00100000 | 0x00010000
        for _ in range(20):
            handle = self._k32.CreateFileW(name, 0xC0000000, 0, None, 3, flags, None)  # read + write, OPEN_EXISTING
            if handle != wintypes.HANDLE(-1).value:
                break
            error = ctypes.get_last_error()
            if error != 231:  # ERROR_PIPE_BUSY: wait for our turn
                raise ctypes.WinError(error)
            self._k32.WaitNamedPipeW(name, 500)
        else:
            raise ConnectionError("VibeView's pipe is busy")
        self._handle = handle
        self._fd = msvcrt.open_osfhandle(handle, os.O_BINARY)
        self._buffer = b""

    def write(self, message):
        data = (json.dumps(message) + "\n").encode("utf-8")
        try:
            while data:
                data = data[os.write(self._fd, data):]
        except OSError:
            raise ConnectionError("VibeView closed the connection") from None

    def read(self, deadline):
        """The next message; TimeoutError after `deadline` (time.monotonic), ConnectionError when VibeView hangs up."""
        while b"\n" not in self._buffer:
            waiting = self._dword(0)
            if not self._k32.PeekNamedPipe(self._handle, None, 0, None, ctypes.byref(waiting), None):
                raise ConnectionError("VibeView closed the connection")
            if waiting.value:
                self._buffer += os.read(self._fd, min(waiting.value, 1 << 20))
            elif time.monotonic() > deadline:
                raise TimeoutError
            else:
                time.sleep(0.01)
        line, self._buffer = self._buffer.split(b"\n", 1)
        return json.loads(line.decode("utf-8"))

    def close(self):
        os.close(self._fd)


def _clean(name):
    return re.sub(r"[^A-Za-z0-9._-]+", "_", name)


class VibeView:
    """The running VibeView. Most methods take `window`: a document tab's number from status() (default: the active one).

    pipe      another pipe name (default: VIBEVIEW_PIPE, else this user's VibeView)
    timeout   seconds to wait for an answer
    progress  called once a second during long requests, with (seconds, message)
    """

    def __init__(self, pipe=None, timeout=200.0, progress=None):
        pipe = pipe or os.environ.get("VIBEVIEW_PIPE")
        self.timeout = timeout
        self.progress = progress
        user = _clean(os.getlogin())[:64] or "user"
        self._name = pipe if pipe and pipe.startswith("\\\\") else "\\\\.\\pipe\\" + (pipe or "vibeview-agent-" + user)
        folder = os.path.join(os.environ.get("APPDATA") or os.path.expanduser("~\\AppData\\Roaming"), "VibeView")
        self._token_file = os.path.join(folder, "agent-token-" + _clean(pipe) if pipe else "agent-token")

    # ---------- requests ----------
    def request(self, method, **params):
        """Sends one request (see "Wire protocol" in AGENTS.md) and returns its result. Ctrl+C cancels it in VibeView."""
        params = {k: v for k, v in params.items() if v is not None}
        deadline = time.monotonic() + self.timeout
        try:
            pipe = _Pipe(self._name)
        except FileNotFoundError:
            raise VibeViewError("not_running", "VibeView is not listening. Open it and turn on Edit > AI Agents... > "
                                               "Allow AI agents to control VibeView.") from None
        except ConnectionError as e:
            raise VibeViewError("closed", str(e)) from None
        try:
            proof = self._greet(pipe, deadline)
            message = {"id": 1, "method": method, "params": params, "proof": proof}
            if self.progress:
                message["progress"] = True
            pipe.write(message)
            try:
                reply = self._answer(pipe, deadline)
            except (KeyboardInterrupt, TimeoutError) as stopped:
                pipe.write({"id": 2, "method": "cancel", "params": {"id": 1}, "proof": proof})
                self._drain(pipe)
                if isinstance(stopped, KeyboardInterrupt):
                    raise
                raise VibeViewError("timeout", "VibeView did not answer %s in %g s" % (method, self.timeout)) from None
        except ConnectionError as e:
            raise VibeViewError("closed", str(e)) from None
        finally:
            pipe.close()
        if "error" in reply:
            raise VibeViewError(reply["error"].get("code", "internal"), reply["error"].get("message", "failed"))
        return reply.get("result") or {}

    def _greet(self, pipe, deadline):
        """Checks that the program at the other end knows the token, and returns our proof that we do."""
        try:
            with open(self._token_file, encoding="utf-8") as f:
                token = f.read().strip().encode()
        except OSError:
            token = b""
        nonce = secrets.token_hex(24)
        pipe.write({"id": 0, "method": "hello", "params": {"nonce": nonce}})
        try:
            theirs = pipe.read(min(deadline, time.monotonic() + 15)).get("result") or {}
        except TimeoutError:
            theirs = {}

        def sign(who):
            text = "vibeview-%s:%s:%s" % (who, nonce, theirs.get("nonce"))
            return hmac.new(token, text.encode(), hashlib.sha256).hexdigest()

        if not token or not theirs.get("nonce") or not hmac.compare_digest(sign("app").encode(), str(theirs.get("proof")).encode()):
            raise VibeViewError("unauthorized", "The program answering on %s is not this user's VibeView, so nothing was "
                                                "sent to it." % self._name)
        return sign("client")

    def _answer(self, pipe, deadline):
        while True:
            message = pipe.read(deadline)
            if message.get("id") != 1:
                continue
            if "progress" not in message:
                return message
            if self.progress:
                self.progress(message["progress"].get("seconds"), message["progress"].get("message") or "")

    @staticmethod
    def _drain(pipe):
        """Waits until the cancellation has arrived."""
        try:
            deadline = time.monotonic() + 2
            while pipe.read(deadline).get("id") != 2:
                pass
        except (ConnectionError, TimeoutError):
            pass

    # ---------- what VibeView can do ----------
    def status(self):
        """Open documents with their atoms, formula, SMILES, layers, results; the permission level; what is running."""
        return self.request("state")

    def run(self, command, window=None):
        """Runs console commands (several separated by ';') and returns what they print. Raises if one fails."""
        r = self.request("run", command=command, window=window)
        if not r.get("success"):
            raise VibeViewError("command_failed", r.get("output") or "the command failed")
        return r.get("output", "")

    def commands(self):
        """Every console command: a list of {usage, summary}."""
        return self.request("commands").get("commands", [])

    def load_smiles(self, smiles, target="replace", window=None):
        """Builds a 3D structure from SMILES. target: "replace", "new" (document) or "layer"."""
        return self.request("load_smiles", smiles=smiles, target=target, window=window)

    def open(self, path, as_layer=False, window=None):
        """Opens a file in a new document, or as a layer of the active one."""
        return self.request("open", path=os.path.abspath(path), as_layer=bool(as_layer), window=window)

    def structure(self, format="xyz", window=None):
        """The structure as text: xyz, mol, sdf, pdb, cml, gjf, smiles, cdxml or mol2d."""
        return self.request("structure", format=format, window=window).get("text", "")

    def results(self, window=None, **conditions):
        """The calculation's results (energies in Hartree). conditions: temperature, pressure, frequency_scale, quasi_rrho."""
        return self.request("results", window=window, **conditions)

    def screenshot(self, path=None, width=1000, height=None, window=None):
        """The 3D view as PNG bytes; also written to `path` if given."""
        r = self.request("screenshot", width=width, height=height, window=window)
        return self._save(path, base64.b64decode(r["png_base64"]))

    def draw(self, path=None, smiles=None, atom_numbers=False, window=None):
        """The 2D drawing of the structure (or of `smiles`) as SVG text; also written to `path`, a .svg or .png file."""
        r = self.request("draw", smiles=smiles, atom_numbers=bool(atom_numbers), window=window)
        if path and str(path).lower().endswith(".png"):
            if "png_base64" not in r:
                raise VibeViewError("failed", "VibeView returned no picture")
            self._save(path, base64.b64decode(r["png_base64"]))
        else:
            self._save(path, r["svg"].encode("utf-8"))
        return r["svg"]

    def compare(self, paths, align_on="heavy", window=None):
        """Overlays files on the structure and returns the RMSD of each layer. align_on: "heavy" or "all" atoms."""
        return self.request("compare", paths=[os.path.abspath(p) for p in paths], align_on=align_on, window=window)

    @staticmethod
    def _save(path, data):
        if path:
            with open(path, "wb") as f:
                f.write(data)
        return data


def main(argv=None):
    parser = argparse.ArgumentParser(prog="vibeview.py",
                                     description="Drive the running VibeView (Edit > AI Agents... must be on).")
    parser.add_argument("--window", type=int, help="document tab, from status (default: the active one)")
    parser.add_argument("--timeout", type=float, default=200.0, help="seconds to wait (default 200)")
    sub = parser.add_subparsers(dest="action", required=True, metavar="action")
    sub.add_parser("status", help="open documents and results, as JSON")
    sub.add_parser("run", help="run console commands").add_argument("command")
    p = sub.add_parser("smiles", help="build a structure from SMILES")
    p.add_argument("smiles")
    p.add_argument("--target", choices=["replace", "new", "layer"], default="replace")
    p = sub.add_parser("open", help="open a file")
    p.add_argument("path")
    p.add_argument("--layer", action="store_true", help="overlay it on the active document")
    sub.add_parser("structure", help="print the structure").add_argument("format", nargs="?", default="xyz")
    sub.add_parser("results", help="print the calculation's results as JSON")
    p = sub.add_parser("screenshot", help="save the 3D view as PNG")
    p.add_argument("path")
    p.add_argument("--width", type=int, default=1000)
    p = sub.add_parser("draw", help="save the 2D drawing as .svg or .png")
    p.add_argument("path")
    p.add_argument("--smiles", help="draw this instead of the document's structure")
    sub.add_parser("compare", help="overlay files and print their RMSD").add_argument("paths", nargs="+")
    a = parser.parse_args(argv)
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")

    def progress(seconds, message):
        if message and sys.stderr.isatty():
            print("%s s  %s" % (seconds, message), file=sys.stderr)

    vv = VibeView(timeout=a.timeout, progress=progress)
    try:
        if a.action == "status":
            print(json.dumps(vv.status(), indent=2, ensure_ascii=False))
        elif a.action == "run":
            print(vv.run(a.command, window=a.window))
        elif a.action == "smiles":
            r = vv.load_smiles(a.smiles, a.target, window=a.window)
            print("%s, %s atoms" % (r.get("built"), r.get("atoms")))
        elif a.action == "open":
            print(json.dumps(vv.open(a.path, a.layer, window=a.window), ensure_ascii=False))
        elif a.action == "structure":
            print(vv.structure(a.format, window=a.window))
        elif a.action == "results":
            print(json.dumps(vv.results(window=a.window), indent=2, ensure_ascii=False))
        elif a.action == "screenshot":
            vv.screenshot(a.path, width=a.width, window=a.window)
        elif a.action == "draw":
            vv.draw(a.path, smiles=a.smiles, window=a.window)
        elif a.action == "compare":
            print(vv.compare(a.paths, window=a.window).get("output", ""))
    except VibeViewError as e:
        print("vibeview: %s" % e, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
