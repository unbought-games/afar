"""Loopback interoperability fixture with a synthetic account and generated HEVC pictures.

Requires Python cryptography, OpenSSL 3 and ffmpeg with libx265. The host key is
ephemeral. Only the fixed fixture identity is accepted. No real desktop is shared.
"""

import argparse
from functools import lru_cache
import hashlib
import hmac
import os
import queue
import re
import secrets
import socket
import socketserver
import struct
import subprocess
import time
import threading
import zlib
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes


def u16(n):
    return struct.pack(">H", n)


def u32(n):
    return struct.pack(">I", n)


def num(b):
    return int.from_bytes(b, "big")


def hash512(*parts):
    return hashlib.sha512(b"".join(parts)).digest()


def take(reader, n):
    result = reader.read(n)
    if len(result) != n:
        raise EOFError("client closed")
    return result


def aes(key, mode, message):
    return Cipher(algorithms.AES(key), mode).encryptor().update(message)


def sasl(step, data):
    return u32(10 + len(data)) + u32(step) + u16(4 + len(data)) + u32(len(data)) + data


class Fixture(socketserver.StreamRequestHandler):
    def rsa_message(self, kind):
        n = num(take(self.rfile, 4))
        assert 10 <= n <= 8192
        body = take(self.rfile, n)
        assert body[:8] == b"\x01\x00RSA1" + u16(kind)
        return body[10:10 + num(body[8:10])]

    def login(self):
        self.wfile.write(b"RFB 003.889\n")
        assert take(self.rfile, 12) == b"RFB 003.889\n"
        self.wfile.write(b"\x01\x21")
        assert take(self.rfile, 1) == b"\x21"
        assert self.rsa_message(0) == b""
        der = self.server.der
        self.wfile.write(u32(len(der) + 7) + b"\x00\x01\x00\x00" + u16(len(der)) + der + b"\x00")
        if getattr(self.server, "expect_cancel", False):
            assert self.rfile.read(1) == b"", "Client sent account data before verifying the changed key"
            print("Changed key: client canceled before credentials", flush=True)
            raise EOFError
        identity = self.server.key.decrypt(self.rsa_message(2), padding.PKCS1v15())
        assert identity == u32(11) + u32(4) + b"afar" + bytes(3)
        # Use the published 4096-bit group with Apple's password prehash.
        n = self.server.modulus
        pad = lambda value: value.to_bytes(512, "big")
        salt = os.urandom(32)
        dk = hashlib.pbkdf2_hmac("sha512", b"fixture-only", salt, 1000, 128)
        x = num(hash512(salt, hash512(b":", dk)))
        verifier = pow(5, x, n)
        b = secrets.randbits(384)
        k = num(hash512(pad(n), pad(5)))
        public = (k * verifier + pow(5, b, n)) % n
        options = b"mda=SHA-512,replay_detection,conf+int=ChaCha20-Poly1305,kdf=SALTED-SHA512-PBKDF2"
        self.wfile.write(sasl(2, b"\x00" + u16(512) + pad(n) + u16(1) + b"\x05\x20" + salt
                              + u16(512) + pad(public) + struct.pack(">Q", 1000) + u16(len(options)) + options))
        p = self.rsa_message(2)
        assert p[:2] == bytes(2) and num(p[2:4]) == len(p) - 4 and p[4:6] == u16(512)
        a = num(p[6:518])
        assert 0 < a < n
        u = num(hash512(pad(a), pad(public)))
        key = hash512(pad(pow(a * pow(verifier, u, n) % n, b, n)))
        mask = bytes(x ^ y for x, y in zip(hash512(pad(n)), hash512(pad(5))))
        proof = hash512(mask, hash512(b""), salt, pad(a), pad(public), key)
        if not hmac.compare_digest(p[519:583], proof):
            self.wfile.write(u32(6) + u32(2) + u16(0))
            raise EOFError
        self.wfile.write(sasl(3, b"\x40" + hash512(pad(a), proof, key) + b"\x10" + os.urandom(16) + bytes(6)) + bytes(4))
        return hashlib.sha256(key).digest()[:16]

    def record(self):
        size = num(take(self.rfile, 2))
        assert 0 < size <= 65520 and size % 16 == 0
        p = self.decrypt.update(take(self.rfile, size))
        assert hmac.compare_digest(hashlib.sha1(u32(self.seq) + p[:-20]).digest(), p[-20:])
        self.seq += 1
        return p[2:2 + num(p[:2])]

    def handle(self):
        video = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            self.request.settimeout(35)
            self.server.connections += 1
            print(f"Connection {self.server.connections}", flush=True)
            if self.server.single_session and self.server.connections != 1:
                return
            wrap = self.login()
            self.server.logins += 1
            print(f"Authenticated login {self.server.logins}", flush=True)
            assert take(self.rfile, 1) == b"\xc1"
            self.wfile.write(u16(1280) + u16(720) + bytes(16) + u32(4) + b"Afar")
            command = take(self.rfile, 1)
            if command == b"\x21":
                take(self.rfile, 1)
                take(self.rfile, num(take(self.rfile, 2)))
                command = take(self.rfile, 1)
            assert command == b"\x12"
            take(self.rfile, 11)
            key, iv = os.urandom(16), os.urandom(16)
            self.wfile.write(bytes(3) + b"\x01" + bytes(8) + u32(0x44f) + u32(1) + aes(wrap, modes.ECB(), key + iv))
            assert take(self.rfile, 12)[:2] == b"\x0a\x00"
            self.decrypt = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
            self.seq = 0
            def requested(record):
                assert record[0] == 0x1d and len(record) == 196
                bw, bh, w, h = struct.unpack_from(">4I", record, 12 + 0x9c)
                assert 0 < w <= bw <= 4096 and 0 < h <= bh <= 4096 and bw * bh <= 3840 * 2160
                return (w, h, bw, bh)

            mode = requested(self.record())
            print(f"Display created {mode}", flush=True)
            armed = False
            encodings = ()
            while True:
                offer = self.record()
                if offer[0] == 9:
                    armed = True
                if offer[0] == 2:
                    encodings = struct.unpack_from(f">{num(offer[2:4])}i", offer, 4)
                if offer[0] == 0x1c:
                    break
            if not armed:
                assert self.record()[0] == 3 and self.record()[0] == 9
            separate_cursor = 0x450 in encodings
            assert bool(num(offer[6:10]) & 4) == separate_cursor
            audio_len = num(offer[10:12])
            key_offset = 128 + audio_len + 46
            session_key = offer[key_offset:key_offset + 46]
            # Send a negotiated canvas, rotate the control key, then announce
            # a login-window display handoff. Video starts after the viewer
            # re-arms updates using the new key and its existing sequence.
            sender = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()

            def reply(body, sequence):
                plaintext = u16(len(body)) + body
                plaintext += bytes((-len(plaintext) - 20) % 16)
                tag = hashlib.sha1(u32(sequence) + plaintext).digest()
                encrypted = sender.update(plaintext + tag)
                self.wfile.write(u16(len(encrypted)) + encrypted)

            video_start = key_offset + 46
            capability = offer[video_start:video_start + num(offer[12:14])]
            reply(bytes([0, 0, 0, 1]) + bytes(8) + u32(1010) + u16(len(capability)) + capability, 0)
            next_key, next_iv = os.urandom(16), os.urandom(16)
            reply(bytes([0, 0, 0, 1]) + bytes(8) + u32(0x44f) + u32(2)
                  + aes(key, modes.ECB(), next_key + next_iv), 1)
            key, iv = next_key, next_iv
            sender = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
            self.decrypt = Cipher(algorithms.AES(key), modes.CBC(iv)).decryptor()
            def layout(mode, seq):
                w, h, bw, bh = mode
                body = u16(5) + struct.pack(">4H", *mode) + bytes(66)
                reply(bytes([0, 0, 0, 1]) + bytes(4) + u16(w) + u16(h) + u32(0x451)
                      + u16(len(body)) + body, seq)
                print(f"Granted logical {w}x{h}, backing {bw}x{bh}", flush=True)

            if self.server.resize == "clamp":
                mode = (*mode[:2], *mode[:2])
            layout(mode, 2)
            arm = self.record()
            if arm[0] == 0x1c:
                offer = arm
                key_offset = 128 + num(offer[10:12]) + 46
                session_key = offer[key_offset:key_offset + 46]
                arm = self.record()
            assert arm[0] == 9 and self.record()[0] == 3
            # The Mini binds the UDP endpoint after processing the offer. Let
            # the viewer send its first report while the port is still closed.
            time.sleep(0.1)
            video.bind(("127.0.0.1", self.server.server_address[1] + 1))
            video.settimeout(12)
            def key_material(material, label, size):
                iv = num(material[32:] + bytes(2)) ^ (label << 64)
                return aes(material[:32], modes.CTR(iv.to_bytes(16, "big")), bytes(size))

            # Only a report authenticated with this session's key identifies its
            # receiver. Stale reports from previous fixture runs can be buffered.
            peer_key = offer[key_offset - 46:key_offset]
            report_key = key_material(peer_key, 4, 20)
            deadline = time.monotonic() + 12
            while True:
                video.settimeout(max(0.01, deadline - time.monotonic()))
                report, client = video.recvfrom(2048)
                if client[0] == self.client_address[0] and len(report) >= 22 and hmac.compare_digest(
                        report[-10:], hmac.digest(report_key, report[:-10], "sha1")[:10]):
                    break
                if time.monotonic() >= deadline:
                    raise TimeoutError
            self.request.settimeout(None)
            switches = queue.Queue()
            paused = threading.Event()
            clicked = threading.Event()
            gone = threading.Event()
            def observe_input():
                granted = mode
                seq = 3
                if separate_cursor:
                    # A magenta cursor with a noncentral hotspot. Keep it out of
                    # the video so the UI tests can identify the local image.
                    size = 32
                    raw = bytes([255, 0, 255, 0]) * (size * size) + bytes([255]) * (size * size)
                    encoder = zlib.compressobj()
                    data = encoder.compress(raw) + encoder.flush(zlib.Z_SYNC_FLUSH)
                    rect = struct.pack(">4HIII", 3, 5, size, size, 0x450, 1003, len(data)) + data
                    # Apple can batch a shape after another pseudo-rectangle.
                    desktop_size = struct.pack(">4Hi", 0, 0, *granted[:2], -223)
                    reply(bytes([0, 0, 0, 2]) + desktop_size + rect, seq)
                    seq += 1
                try:
                    while True:
                        event = self.record()
                        if event[0] == 0x1d:
                            preferred = requested(event)
                            print(f"Resize {preferred}", flush=True)
                            if self.server.resize == "ignore":
                                continue
                            if self.server.resize == "pause":
                                paused.set()
                                time.sleep(17)
                                paused.clear()
                            if self.server.resize == "late":
                                time.sleep(2)
                            if self.server.resize == "clamp":
                                w, h = preferred[:2]
                                preferred = (w, h, w, h)
                            granted = preferred
                            layout(granted, seq)
                            seq += 1
                        elif event[0] == 0x1c:
                            assert bool(num(event[6:10]) & 4) == separate_cursor
                            offset = 128 + num(event[10:12]) + 46
                            if self.server.pause_on_click and clicked.is_set():
                                continue  # Model a host that retains the previous media keys.
                            switches.put((granted, event[offset:offset + 46]))
                            capability = event[offset + 46:]
                            reply(bytes([0, 0, 0, 1]) + bytes(8) + u32(1010) + u16(len(capability)) + capability, seq)
                            seq += 1
                        elif len(event) == 18 and event[0] == 16:
                            block = Cipher(algorithms.AES(key), modes.ECB()).decryptor().update(event[2:])
                            if block[10:12] == bytes([255, 1]):
                                x, y = struct.unpack_from(">HH", block, 12)
                                print(f"Click {x},{y} in {granted[:2]}", flush=True)
                                if not self.server.check_edge or (x == granted[0] - 1 and abs(y - granted[1] // 2) <= 1):
                                    clicked.set()
                except (EOFError, OSError):
                    gone.set()

            threading.Thread(target=observe_input, daemon=True).start()
            if self.server.block_video:
                gone.wait(35)
                return
            paused_on_click = False
            switches.put((mode, session_key))
            group = 0
            first = True
            while not gone.is_set():
                if self.server.pause_on_click and clicked.is_set() and not paused_on_click:
                    paused_on_click = True
                    if gone.wait(27):
                        break
                while paused.is_set() and not gone.is_set():
                    time.sleep(0.05)
                if not switches.empty():
                    mode, session_key = switches.get()
                    crypt = key_material(session_key, 0, 32)
                    auth = key_material(session_key, 1, 20)
                    salt = num(key_material(session_key, 2, 14)) << 16
                    sequences = [0] * self.server.strips
                    order = 0
                    group += 1
                    clicked.clear()
                _, _, width, height = mode
                rows = height if self.server.strips == 1 else ((height + 255) // 256) * 64
                frame = 0
                for nal in self.server.clip(width, rows, clicked.is_set()):
                    kind = (nal[0] >> 1) & 63
                    slot = frame % self.server.strips if kind < 32 else 0
                    source = 0x12345678 + group * 4 + slot
                    timestamp = (order * 3000) & 0xffffffff
                    don = u16(order & 0xffff) if self.server.strips == 4 else b""
                    if len(nal) < 1000:
                        packets = [nal[:2] + don + nal[2:]]
                    else:
                        chunks = [nal[i:i+1000] for i in range(2, len(nal), 1000)]
                        packets = [bytes([(nal[0] & 0x81) | 98, nal[1],
                                          kind | (128 if j == 0 else 0) | (64 if j + 1 == len(chunks) else 0)])
                                   + don + chunk for j, chunk in enumerate(chunks)]
                    for j, payload in enumerate(packets):
                        index = sequences[slot]
                        seq = index & 0xffff
                        header = bytes([0x80, 100 | (128 if j+1 == len(packets) else 0)]) + u16(seq) + u32(timestamp) + u32(source)
                        iv = salt ^ (source << 64) ^ (index << 16)
                        wire = header + aes(crypt, modes.CTR(iv.to_bytes(16, "big")), payload)
                        video.sendto(wire + hmac.digest(auth, wire + u32(index >> 16), "sha1")[:10], client)
                        sequences[slot] += 1
                    order += 1
                    if kind < 32:
                        frame += 1
                        time.sleep(1 / (self.server.frame_rate * self.server.strips))
                if first:
                    print("Sent first synthetic video sequence", flush=True)
                    first = False
        except (EOFError, BrokenPipeError, ConnectionResetError, TimeoutError):
            pass
        finally:
            video.close()
            print(f"Closed connection {self.server.connections}", flush=True)


class SavedComputerFixture(Fixture):
    """Fresh process per test. Attempts 3/5 rotate the key, 6 withdraws it."""
    def handle(self):
        self.server.attempt += 1
        attempt = self.server.attempt
        if attempt == 6:
            self.wfile.write(b"RFB 003.889\n")
            take(self.rfile, 12)
            self.wfile.write(bytes([1, 2]))
            # The legacy worker can pause before selecting security type 2.
            selected = self.rfile.read(1)
            assert selected in (b"", bytes([2]))
            if selected:
                self.wfile.write(os.urandom(16))
                assert self.rfile.read(1) == b"", "Client answered the legacy password challenge"
            print("Missing key: client canceled before credentials", flush=True)
            return
        self.server.key = self.server.keys[1 if attempt == 3 or attempt >= 5 else 0]
        self.server.der = self.server.key.public_key().public_bytes(
            serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        self.server.expect_cancel = attempt == 3
        super().handle()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=15940)
    parser.add_argument("--openssl", default="openssl")
    parser.add_argument("--strips", type=int, choices=(1, 4), default=1)
    parser.add_argument("--saved-computers-test", action="store_true",
                        help="Exercise matching, changed and missing keys for SavedComputerTests")
    parser.add_argument("--resize", choices=("accept", "ignore", "late", "clamp", "pause"), default="accept")
    parser.add_argument("--check-edge", action="store_true")
    parser.add_argument("--single-session", action="store_true", help="Reject any replacement connection")
    parser.add_argument("--block-video", action="store_true", help="Keep authenticated TCP open while withholding UDP video")
    parser.add_argument("--pause-on-click", action="store_true", help="Withhold UDP for 27 seconds after the first pointer press")
    args = parser.parse_args()
    params = subprocess.check_output([args.openssl, "genpkey", "-genparam", "-algorithm", "DH", "-pkeyopt", "group:modp_4096"])
    @lru_cache(maxsize=16)
    def clip(width, height, clicked):
        pattern = "testsrc2=size"
        if clicked:
            pattern = "color=c=0x22bb55:size"
        elif args.saved_computers_test:
            pattern = "color=c=0x357c88:size"
        source = f"{pattern}={width}x{height}:rate=24"
        stream = subprocess.check_output(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", source,
                                          "-vf", "format=yuv444p", "-frames:v", "8", "-c:v", "libx265", "-x265-params",
                                          "pools=none:frame-threads=1:bframes=0:log-level=error", "-f", "hevc", "pipe:1"])
        nals = [nal for nal in re.split(b"\x00\x00(?:\x00)?\x01", stream) if nal]
        if args.strips == 1:
            assert [(nal[0] >> 1) & 63 for nal in nals[:3]] == [32, 33, 34]
            # The Mini sends these in a single AP with ordinary HEVC lengths.
            aggregate = bytes([48 << 1, 1]) + b"".join(u16(len(n)) + n for n in nals[:3])
            nals = [aggregate] + nals[3:]
        return nals

    handler = SavedComputerFixture if args.saved_computers_test else Fixture
    with socketserver.TCPServer(("127.0.0.1", args.port), handler) as server:
        server.modulus = serialization.load_pem_parameters(params).parameter_numbers().p
        server.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        server.der = server.key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        if args.saved_computers_test:
            server.keys = [server.key, rsa.generate_private_key(public_exponent=65537, key_size=2048)]
            server.attempt = 0
        server.pause_on_click = args.pause_on_click
        server.block_video = args.block_video
        server.strips = args.strips
        server.frame_rate = 6 if args.saved_computers_test else 24
        server.clip = clip
        server.connections = server.logins = 0
        server.resize = args.resize
        server.check_edge = args.check_edge
        server.single_session = args.single_session
        print("Fixture public key", hashlib.sha256(server.der).hexdigest(), flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
