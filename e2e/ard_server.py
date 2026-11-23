#!/usr/bin/env python3
"""Stand-in for macOS Screen Sharing login: Apple Remote Desktop auth (RFB security type 30).

Accepts one username and password, then serves a 64x64 desktop with a deterministic live update.
Usage: ard_server.py PORT USERNAME PASSWORD
"""
import argparse
import hashlib
import os
import select
import socket
import struct
import subprocess
import threading
import time

# The 1024-bit group and generator a Mac sends.
PRIME = int(
    "ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74"
    "020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f1437"
    "4fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed"
    "ee386bfb5a899fa5ae9f24117c4b1fe649286651ece65381ffffffffffffffff",
    16,
)
GENERATOR = 2
KEY_LENGTH = 128


def read(connection, count):
    data = b""
    while len(data) < count:
        chunk = connection.recv(count - len(data))
        if not chunk:
            raise EOFError
        data += chunk
    return data


def decrypt(ciphertext, key):
    command = ["openssl", "enc", "-d", "-aes-128-ecb", "-nopad", "-K", key.hex()]
    return subprocess.run(command, input=ciphertext, capture_output=True, check=True).stdout


def c_string(data):
    return data.split(b"\0", 1)[0].decode()


def serve(connection, username, password, x11_port=None, stall=False):
    with connection:
        connection.sendall(b"RFB 003.889\n")
        read(connection, 12)
        connection.sendall(bytes([1, 30]))
        if read(connection, 1) != bytes([30]):
            return

        private_key = int.from_bytes(os.urandom(KEY_LENGTH), "big") % PRIME
        public_key = pow(GENERATOR, private_key, PRIME)
        connection.sendall(
            struct.pack(">HH", GENERATOR, KEY_LENGTH)
            + PRIME.to_bytes(KEY_LENGTH, "big")
            + public_key.to_bytes(KEY_LENGTH, "big")
        )

        ciphertext = read(connection, 128)
        client_key = int.from_bytes(read(connection, KEY_LENGTH), "big")
        secret = pow(client_key, private_key, PRIME).to_bytes(KEY_LENGTH, "big")
        credentials = decrypt(ciphertext, hashlib.md5(secret).digest())

        if (c_string(credentials[:64]), c_string(credentials[64:])) != (username, password):
            reason = b"Authentication or authorization failure"
            connection.sendall(struct.pack(">II", 1, len(reason)) + reason)
            return

        connection.sendall(struct.pack(">I", 0))
        if x11_port:
            share_x11(connection, x11_port)
            return
        read(connection, 1)
        name = b"ard-server"
        pixel_format = struct.pack(">BBBBHHHBBB3x", 32, 24, 0, 1, 255, 255, 255, 16, 8, 0)
        connection.sendall(struct.pack(">HH", 64, 64) + pixel_format + struct.pack(">I", len(name)) + name)
        serve_desktop(connection, stall)


def share_x11(client, port):
    """Bridge the fixture login to the local password-protected X desktop."""
    with socket.create_connection(("127.0.0.1", port)) as backend:
        if read(backend, 12) != b"RFB 003.008\n":
            raise ValueError("unexpected x11vnc banner")
        backend.sendall(b"RFB 003.008\n")
        offers = read(backend, read(backend, 1)[0])
        if 2 not in offers:
            raise ValueError("expected VNC password authentication")
        backend.sendall(b"\x02")
        challenge = read(backend, 16)
        password = os.environ["VNC_PASSWORD"].encode("ascii")[:8].ljust(8, b"\0")
        key = bytes(int(f"{byte:08b}"[::-1], 2) for byte in password)
        response = subprocess.run(
            ["openssl", "enc", "-des-ecb", "-provider", "legacy", "-nopad", "-K", key.hex()],
            input=challenge, capture_output=True, check=True,
        )
        backend.sendall(response.stdout)
        if read(backend, 4) != bytes(4):
            raise ValueError("local desktop login failed")
        while True:
            ready, _, _ = select.select([client, backend], [], [])
            for source in ready:
                data = source.recv(65536)
                if not data:
                    return
                (backend if source is client else client).sendall(data)


def serve_desktop(connection, stall):
    """The watch profile requests BGRX Raw. Render red, then change the right half to green."""
    sent_first = sent_change = False
    wake_requested = wake_replied = False
    while True:
        message = read(connection, 1)[0]
        if message == 0:  # SetPixelFormat
            read(connection, 19)
        elif message == 2:  # SetEncodings
            read(connection, 1)
            count = struct.unpack(">H", read(connection, 2))[0]
            read(connection, count * 4)
            if sent_first:
                wake_requested = True
        elif message == 3:  # FramebufferUpdateRequest
            incremental, x, y, w, h = struct.unpack(">BHHHH", read(connection, 9))
            if not incremental and sent_first and (x, y, w, h) == (0, 0, 1, 1):
                if stall:
                    # A sleeping Mac processes control messages but withholds
                    # pixels until a new SetEncodings declares viewer activity.
                    if not wake_requested or wake_replied:
                        continue
                    time.sleep(4)  # Give the simulator time to observe the paused state.
                    wake_replied = True  # Then simulate a persistent outage.
                header = struct.pack(">BBHHHHHi", 0, 0, 1, 0, 0, 1, 1, 0)
                connection.sendall(header + bytes([0, 0, 255, 0]))
                continue
            if not incremental:
                x, width, pixel = 0, 64, bytes([0, 0, 255, 0])
                sent_first = True
            elif sent_first and not sent_change:
                x, width, pixel = 32, 32, bytes([0, 255, 0, 0])
                sent_change = True
            else:
                continue  # A static desktop leaves the incremental request pending.
            header = struct.pack(">BBHHHHHi", 0, 0, 1, x, 0, width, 64, 0)
            connection.sendall(header + pixel * (width * 64))
        elif message == 4:  # KeyEvent
            read(connection, 7)
        elif message == 5:  # PointerEvent
            read(connection, 5)
        else:
            # Other encodings/input are exercised by x11vnc. Legacy login tests
            # only need this peer to keep the session open until disconnect.
            while connection.recv(4096):
                pass
            return


def handle(connection, username, password, x11_port, stall):
    try:
        serve(connection, username, password, x11_port, stall)
    except (EOFError, OSError):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port", type=int)
    parser.add_argument("username")
    parser.add_argument("password")
    parser.add_argument("--x11-port", type=int)
    parser.add_argument("--stall", action="store_true", help="Require a display wake, then stop replying")
    parser.add_argument("--bind", default="127.0.0.1")
    args = parser.parse_args()
    listener = socket.socket()
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((args.bind, args.port))
    listener.listen()
    while True:
        connection, _ = listener.accept()
        threading.Thread(target=handle, args=(connection, args.username, args.password, args.x11_port, args.stall), daemon=True).start()


if __name__ == "__main__":
    main()
