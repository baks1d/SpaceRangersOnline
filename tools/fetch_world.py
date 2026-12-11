#!/usr/bin/env python3
"""Download the server world save from a running Rangers Online host.

Protocol: raw TCP framed as [uint32 LE length][payload]. Request payload is
'ROW1' + uint32 version. The host answers with 'ROW2' chunks:
  'ROW2' + uint32 total + uint32 index + uint32 chunk_size + data
The result is a regular game save that the client can autoload.

Usage:
  python tools/fetch_world.py --host 192.168.0.192 --port 27861 \
      --out C:\path\client-world.sav
"""

import argparse
import socket
import struct
import sys
import time


def recv_exact(sock: socket.socket, count: int) -> bytes:
    data = bytearray()
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        if not chunk:
            raise ConnectionError("connection closed")
        data.extend(chunk)
    return bytes(data)


def recv_frame(sock: socket.socket) -> bytes:
    (size,) = struct.unpack("<I", recv_exact(sock, 4))
    if size == 0 or size > 2_000_000:
        raise ValueError(f"invalid frame size {size}")
    return recv_exact(sock, size)


def fetch(host: str, port: int, out_path: str, timeout: float) -> int:
    deadline = time.monotonic() + timeout
    sock = None
    while True:
        try:
            sock = socket.create_connection((host, port), timeout=5)
            break
        except OSError as error:
            if time.monotonic() >= deadline:
                print(f"cannot connect: {error}", file=sys.stderr)
                return 2
            time.sleep(1)

    try:
        payload = b"ROW1" + struct.pack("<I", 1)
        sock.sendall(struct.pack("<I", len(payload)) + payload)

        collected = bytearray()
        total = None
        expected_index = 0
        while True:
            frame = recv_frame(sock)
            magic = frame[:4]
            if magic == b"ROE1":
                (code,) = struct.unpack("<I", frame[4:8])
                print(f"server error {code}", file=sys.stderr)
                return 3
            if magic != b"ROW2" or len(frame) < 16:
                print(f"unexpected frame {magic!r}", file=sys.stderr)
                return 4
            frame_total, index, chunk_size = struct.unpack("<III", frame[4:16])
            data = frame[16 : 16 + chunk_size]
            if total is None:
                total = frame_total
            if index != expected_index:
                print(f"chunk order {index} != {expected_index}", file=sys.stderr)
                return 5
            collected.extend(data)
            expected_index += 1
            print(f"chunk {index}: {len(collected)}/{total}", flush=True)
            if len(collected) >= total:
                break
        if total is not None and len(collected) != total:
            print(f"size mismatch {len(collected)} != {total}", file=sys.stderr)
            return 6
        with open(out_path, "wb") as handle:
            handle.write(collected)
        print(f"saved {len(collected)} bytes to {out_path}")
        return 0
    except (OSError, ValueError, ConnectionError) as error:
        print(f"fetch failed: {error}", file=sys.stderr)
        return 7
    finally:
        sock.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", type=int, default=27861)
    parser.add_argument("--out", required=True)
    parser.add_argument("--timeout", type=float, default=120)
    args = parser.parse_args()
    return fetch(args.host, args.port, args.out, args.timeout)


if __name__ == "__main__":
    sys.exit(main())
