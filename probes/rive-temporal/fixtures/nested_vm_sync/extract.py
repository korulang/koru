"""Capture and lower the nested_vm_sync fixture to Koru.

`rive --publish` needs a login, but `rive <dir> --serve=<port>` streams every
rebuild over a local websocket without one. This script:

  1. spawns `rive . --serve=<port>` in this directory,
  2. reads the RVLK-framed build off `ws://127.0.0.1:<port>/ws`,
  3. lifts the embedded RIVE section to nested_vm_sync.riv,
  4. decodes it, drops the CLI scaffolding the strict router reader does not
     model (manifest asset, file-asset contents, the RiveCLIBootUp view model,
     the unsigned-build watermark artboards), remaps object indices, and
  5. runs router_dyn.generate() into nested_vm_sync.kz.

Run from anywhere:  python3 extract.py
"""
import base64
import json
import os
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
RIVE_CLI = Path.home() / ".rive" / "bin" / "rive"
PORT = 18999
RIVE_MAGIC = b"RIVE"

sys.path.insert(0, str(HERE.parent.parent))
from import_riv import decode  # noqa: E402
from router_dyn import generate  # noqa: E402


def capture_riv(port):
    sock = socket.create_connection(("127.0.0.1", port), timeout=10)
    key = base64.b64encode(os.urandom(16)).decode()
    sock.sendall((f"GET /ws HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                  "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                  f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
                  ).encode())
    buf = b""
    while b"\r\n\r\n" not in buf:
        buf += sock.recv(4096)
    head, buf = buf.split(b"\r\n\r\n", 1)
    if b"101" not in head.split(b"\r\n", 1)[0]:
        raise RuntimeError(f"websocket refused: {head!r}")

    def exact(n):
        nonlocal buf
        while len(buf) < n:
            chunk = sock.recv(65536)
            if not chunk:
                raise EOFError
            buf += chunk
        out, buf = buf[:n], buf[n:]
        return out

    payloads = []
    sock.settimeout(15)
    try:
        while True:
            b1, b2 = exact(2)
            ln = b2 & 0x7F
            if ln == 126:
                ln = struct.unpack(">H", exact(2))[0]
            elif ln == 127:
                ln = struct.unpack(">Q", exact(8))[0]
            mask = exact(4) if b2 & 0x80 else b""
            data = exact(ln)
            if mask:
                data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
            if b1 & 0x0F in (1, 2):
                payloads.append(data)
    except (EOFError, socket.timeout):
        pass
    sock.close()
    return b"".join(payloads)


def unwrap_riv(payloads):
    """RVLK frames carry `01000000` then the RIVE file; return its bytes."""
    pos = 0
    sections = []
    while pos + 12 <= len(payloads) and payloads[pos:pos + 4] == b"RVLK":
        length = struct.unpack("<I", payloads[pos + 8:pos + 12])[0]
        sections.append(payloads[pos + 12:pos + 12 + length])
        pos += 12 + length
    for section in sections:
        i = section.find(RIVE_MAGIC)
        if i >= 0:
            return section[i:]
    raise RuntimeError("no RIVE section in build payloads")


def sanitize(decoded):
    """Drop CLI scaffolding and remap object indices for the strict reader."""
    objects = decoded["objects"]
    # ManifestAsset / FileAssetContents by type; the RiveCLIBootUp view
    # model, its instance, and that instance's value objects by stream
    # position (value objects carry no parent link — they follow their
    # ViewModelInstance until the next container object).
    drop = {i for i, o in enumerate(objects)
            if o["type_name"] in ("ManifestAsset", "FileAssetContents")}
    vm_ord = {}
    boot_ord = None
    n = 0
    for i, o in enumerate(objects):
        if o["type_name"] == "ViewModel":
            name = next((str(p["value"].get("bytes", ""))
                         for p in o["props"] if p["key"] == 557), "")
            vm_ord[i] = n
            n += 1
            if name == "RiveCLIBootUp":
                drop.add(i)
                boot_ord = n - 1
    if boot_ord is not None:
        current_inst = None
        for i, o in enumerate(objects):
            t = o["type_name"]
            f = {p["key"]: p["value"] for p in o["props"]}
            if t == "ViewModelInstance":
                current_inst = i
                if f.get(566) == boot_ord:
                    drop.add(i)
            elif (current_inst is not None and current_inst in drop
                  and t not in ("ViewModel", "ViewModelInstance",
                                "Artboard")):
                drop.add(i)
    # Unsigned builds append watermark artboards after the authored ones.
    watermark = len(objects)
    for i, o in enumerate(objects):
        if o["type_name"] == "Artboard" and any(
                p["key"] == 4 and str(p["value"].get("bytes", "")).startswith("NuRive")
                for p in o["props"]):
            watermark = i
            break
    drop |= set(range(watermark, len(objects)))
    keep = [i for i in range(len(objects)) if i not in drop]
    remap = {old: new for new, old in enumerate(keep)}
    out = []
    for old in keep:
        obj = json.loads(json.dumps(objects[old]))
        for field in ("parent_obj", "style_obj"):
            value = obj.get(field, -1)
            if isinstance(value, int) and value >= 0:
                obj[field] = remap.get(value, value)
        if obj["type_name"] == "Artboard":
            obj["props"] = [p for p in obj["props"]
                            if p["key"] not in (196, 236)]
        if obj["type_name"] in ("ViewModelInstanceTrigger", "ViewModelInstanceBoolean"):
            keys = {p["key"] for p in obj["props"]}
            if 5 not in keys:
                obj["props"].append({"key": 5, "name": "Component.parentId",
                                     "field": 0, "value": {"uint": 0}})
        out.append(obj)
    result = dict(decoded)
    result["objects"] = out
    return result


def main():
    proc = subprocess.Popen([str(RIVE_CLI), ".", f"--serve={PORT}"],
                            cwd=HERE, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL)
    try:
        riv = None
        for _ in range(100):
            try:
                payloads = capture_riv(PORT)
                riv = unwrap_riv(payloads)
                break
            except OSError:
                time.sleep(0.2)
        if riv is None:
            raise RuntimeError("rive --serve never came up")
        (HERE / "nested_vm_sync.riv").write_bytes(riv)
        decoded = decode(HERE / "nested_vm_sync.riv")
        source = generate(sanitize(decoded), capacity=8)
        (HERE / "nested_vm_sync.kz").write_text(source)
        print(f"wrote nested_vm_sync.riv ({len(riv)} bytes) and "
              f"nested_vm_sync.kz ({len(source.splitlines())} lines)")
    finally:
        proc.terminate()
        proc.wait(timeout=10)


if __name__ == "__main__":
    main()
