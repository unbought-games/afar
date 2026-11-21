#!/usr/bin/env python3
"""Tries a macOS Screen Sharing login the way third-party VNC clients do (RFB security type 30).

Independent of the app, so it tells a rejected account apart from a client bug.
Usage: ard_login_check.py USERNAME [HOST] [PORT]   (prompts for the password)
"""
import getpass
import hashlib
import os
import socket
import struct
import subprocess
import sys


def read(connection, count):
    data = b""
    while len(data) < count:
        chunk = connection.recv(count - len(data))
        if not chunk:
            raise EOFError("server closed the connection")
        data += chunk
    return data


def encrypt(plaintext, key):
    command = ["openssl", "enc", "-aes-128-ecb", "-nopad", "-K", key.hex()]
    return subprocess.run(command, input=plaintext, capture_output=True, check=True).stdout


def field(text):
    data = text.encode()[:63] + b"\0"
    return data + os.urandom(64 - len(data))


def main():
    username = sys.argv[1]
    host = sys.argv[2] if len(sys.argv) > 2 else "mini.forest-tetra.ts.net"
    port = int(sys.argv[3]) if len(sys.argv) > 3 else 5900
    password = getpass.getpass(f"Password for {username}@{host}: ")

    with socket.create_connection((host, port), timeout=10) as connection:
        print("Server version:", read(connection, 12).decode().strip())
        connection.sendall(b"RFB 003.008\n")
        offered = list(read(connection, read(connection, 1)[0]))
        print("Security types offered:", offered)
        if 30 not in offered:
            sys.exit("The server does not offer Apple Remote Desktop auth (type 30).")
        connection.sendall(bytes([30]))

        generator, key_length = struct.unpack(">HH", read(connection, 4))
        prime = int.from_bytes(read(connection, key_length), "big")
        server_key = int.from_bytes(read(connection, key_length), "big")

        private_key = int.from_bytes(os.urandom(key_length), "big") % prime
        public_key = pow(generator, private_key, prime)
        secret = pow(server_key, private_key, prime).to_bytes(key_length, "big")

        ciphertext = encrypt(field(username) + field(password), hashlib.md5(secret).digest())
        connection.sendall(ciphertext + public_key.to_bytes(key_length, "big"))

        if struct.unpack(">I", read(connection, 4))[0] == 0:
            print("ACCEPTED: the server took this username and password.")
            return
        reason = read(connection, struct.unpack(">I", read(connection, 4))[0]).decode(errors="replace")
        print("REJECTED by the server:", reason)


if __name__ == "__main__":
    main()
