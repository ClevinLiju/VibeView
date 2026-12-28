#!/usr/bin/env python3
"""Drive VibeView from Python (3.8 or later, no packages needed).

    import vibeview
    vv = vibeview.VibeView()
    vv.load_smiles("CC(=O)Oc1ccccc1C(=O)O")
    print(vv.structure("xyz"))
    vv.screenshot("aspirin.png", width=1600)
    vv.run("measure 1 2")

or from a terminal:

    python3 vibeview.py status
    python3 vibeview.py run "select C; color C red"
    python3 vibeview.py --help

Turn on Settings > AI Agents > "Allow AI agents to control VibeView" first. What a script may do is set there too
(View & build, Ask me or Full control), and what it asks for is shown in the window's command line.

VibeView listens on a socket that only programs of this user can open; nothing goes over the network.
"""

import argparse
import base64
import json
import os
import socket
import sys
import time

__all__ = ["VibeView", "VibeViewError"]


class VibeViewError(Exception):
    """VibeView refused or failed a request. `code` says why: not_allowed, not_found, cancelled, timeout, ..."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class VibeView:
    """The running VibeView. Most methods take `window`: a window's number from status() (default: the front one).

    path      another socket (default: VIBEVIEW_SOCKET, else this user's VibeView)
    timeout   seconds to wait for an answer
    progress  called about once a second during long requests, with (seconds, message)
    """

    def __init__(self, path=None, timeout=200.0, progress=None):
        self.timeout = timeout
        self.progress = progress
        self._path = path or os.environ.get("VIBEVIEW_SOCKET") or os.path.expanduser(
            "~/Library/Application Support/VibeView/agent.sock")

    # ---------- requests ----------
    def request(self, method, **params):
        """Sends one request (see "Wire protocol" in AGENTS.md) and returns its result. Ctrl+C cancels it in VibeView."""
        params = {k: v for k, v in params.items() if v is not None}
        extra = float(params.get("timeout") or 600) if params.get("wait") else 0
        deadline = time.monotonic() + self.timeout + extra
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            sock.connect(self._path)
        except OSError:
            sock.close()
            raise VibeViewError("not_running", "VibeView is not listening. Open it and turn on Settings > AI Agents > "
                                               "Allow AI agents to control VibeView.") from None
        self._buffer = b""
        try:
            message = {"id": 1, "method": method, "params": params}
            if self.progress:
                message["progress"] = True
            self._write(sock, message)
            try:
                reply = self._answer(sock, deadline)
            except (KeyboardInterrupt, TimeoutError) as stopped:
                self._write(sock, {"id": 2, "method": "cancel", "params": {"id": 1}})
                self._drain(sock)
                if isinstance(stopped, KeyboardInterrupt):
                    raise
                raise VibeViewError("timeout", "VibeView did not answer %s in %g s" % (method, self.timeout + extra)) from None
        except ConnectionError:
            raise VibeViewError("closed", "VibeView closed the connection") from None
        finally:
            sock.close()
        if "error" in reply:
            raise VibeViewError(reply["error"].get("code", "internal"), reply["error"].get("message", "failed"))
        return reply.get("result") or {}

    @staticmethod
    def _write(sock, message):
        sock.settimeout(None)
        sock.sendall((json.dumps(message) + "\n").encode("utf-8"))

    def _read(self, sock, deadline):
        """The next message; TimeoutError after `deadline` (time.monotonic), ConnectionError when VibeView hangs up."""
        while b"\n" not in self._buffer:
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError
            sock.settimeout(left)
            try:
                data = sock.recv(1 << 20)
            except socket.timeout:
                raise TimeoutError from None
            if not data:
                raise ConnectionError
            self._buffer += data
        line, self._buffer = self._buffer.split(b"\n", 1)
        return json.loads(line.decode("utf-8"))

    def _answer(self, sock, deadline):
        while True:
            message = self._read(sock, deadline)
            if message.get("id") != 1:
                continue
            if "progress" not in message:
                return message
            if self.progress:
                self.progress(message["progress"].get("seconds"), message["progress"].get("message") or "")

    def _drain(self, sock):
        """Waits until the cancellation has arrived."""
        try:
            deadline = time.monotonic() + 2
            while self._read(sock, deadline).get("id") != 2:
                pass
        except (ConnectionError, TimeoutError):
            pass

    # ---------- what VibeView can do ----------
    def status(self):
        """Open windows with their atoms, formula, SMILES, layers, results; the permission level; what is running."""
        return self.request("state")

    def run(self, command, window=None, wait=False, wait_timeout=600):
        """Runs commands (several separated by ';') and returns what they print. Raises if one fails.

        wait: come back when the calculation or grid the command starts has finished (or after wait_timeout seconds)."""
        r = self.request("run", command=command, window=window, wait=wait or None, timeout=wait_timeout if wait else None)
        if not r.get("success"):
            raise VibeViewError("command_failed", r.get("output") or "the command failed")
        return r.get("output", "")

    def commands(self):
        """Every console command: a list of {usage, summary}."""
        return self.request("commands").get("commands", [])

    def load_smiles(self, smiles, target="replace", window=None):
        """Builds a 3D structure from SMILES. target: "replace", "new" (window) or "layer"."""
        return self.request("load_smiles", smiles=smiles, target=target, window=window)

    def open(self, path, as_layer=False, window=None):
        """Opens a file in a new window, or as a layer of the front one."""
        return self.request("open", path=os.path.abspath(path), as_layer=bool(as_layer), window=window)

    def structure(self, format="xyz", window=None):
        """The structure as text: xyz, mol, sdf, pdb, cml, com, smiles, cdxml or mol2d."""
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
        """Overlays files on the structure and returns the RMSD table. align_on: "heavy" or "all" atoms."""
        quoted = " ".join('"%s"' % os.path.abspath(p).replace("\\", "\\\\").replace('"', '\\"') for p in paths)
        return self.run("layer add %s; layer align %s" % (quoted, "all" if align_on == "all" else "heavy"), window=window)

    @staticmethod
    def _save(path, data):
        if path:
            with open(path, "wb") as f:
                f.write(data)
        return data


def main(argv=None):
    parser = argparse.ArgumentParser(prog="vibeview.py",
                                     description="Drive the running VibeView (Settings > AI Agents must be on).")
    parser.add_argument("--window", type=int, help="window number, from status (default: the front one)")
    parser.add_argument("--timeout", type=float, default=200.0, help="seconds to wait (default 200)")
    sub = parser.add_subparsers(dest="action", required=True, metavar="action")
    sub.add_parser("status", help="open windows and results, as JSON")
    p = sub.add_parser("run", help="run VibeView commands")
    p.add_argument("command")
    p.add_argument("--wait", action="store_true", help="wait for the calculation or grid it starts")
    p = sub.add_parser("smiles", help="build a structure from SMILES")
    p.add_argument("smiles")
    p.add_argument("--target", choices=["replace", "new", "layer"], default="replace")
    p = sub.add_parser("open", help="open a file")
    p.add_argument("path")
    p.add_argument("--layer", action="store_true", help="overlay it on the front window")
    sub.add_parser("structure", help="print the structure").add_argument("format", nargs="?", default="xyz")
    sub.add_parser("results", help="print the calculation's results as JSON")
    p = sub.add_parser("screenshot", help="save the 3D view as PNG")
    p.add_argument("path")
    p.add_argument("--width", type=int, default=1000)
    p = sub.add_parser("draw", help="save the 2D drawing as .svg or .png")
    p.add_argument("path")
    p.add_argument("--smiles", help="draw this instead of the window's structure")
    sub.add_parser("compare", help="overlay files and print their RMSD").add_argument("paths", nargs="+")
    a = parser.parse_args(argv)

    def progress(seconds, message):
        if message and sys.stderr.isatty():
            print("%s s  %s" % (seconds, message), file=sys.stderr)

    vv = VibeView(timeout=a.timeout, progress=progress)
    try:
        if a.action == "status":
            print(json.dumps(vv.status(), indent=2, ensure_ascii=False))
        elif a.action == "run":
            print(vv.run(a.command, window=a.window, wait=a.wait))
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
            print(vv.compare(a.paths, window=a.window))
    except VibeViewError as e:
        print("vibeview: %s" % e, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
