#!/usr/bin/env python3
"""端到端自检：起一个 dry-run 的服务，按手机端的方式走一遍握手 + 签名 + 重放攻击。"""
import base64
import hashlib
import hmac
import json
import os
import socket
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "macos", "build", "fingo-lan")
ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


def decode_code(text: str) -> bytes:
    value = 0
    bits = 0
    out = bytearray()
    for ch in text.upper():
        if ch in "- ":
            continue
        ch = {"I": "1", "L": "1", "O": "0", "U": "V"}.get(ch, ch)
        value = (value << 5) | ALPHABET.index(ch)
        bits += 5
        if bits >= 8:
            out.append((value >> (bits - 8)) & 0xFF)
            bits -= 8
    return bytes(out)


def read_line(sock) -> dict:
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = sock.recv(1)
        if not chunk:
            raise RuntimeError("connection closed")
        buf += chunk
    return json.loads(buf.decode())


def request(port: int, secret: bytes, tamper: bool = False):
    with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
        sock.sendall(b'{"v":1,"t":"hello"}\n')
        chal = read_line(sock)
        nonce, mac = chal["nonce"], chal["mac"]
        sig = hmac.new(secret, f"FINGOLAN-V1|{nonce}|{mac}".encode(), hashlib.sha256).digest()
        if tamper:
            sig = bytes([sig[0] ^ 0xFF]) + sig[1:]
        body = {"v": 1, "t": "unlock", "nonce": nonce, "mac": mac,
                "sig": base64.b64encode(sig).decode()}
        sock.sendall((json.dumps(body) + "\n").encode())
        return nonce, read_line(sock)


def replay(port: int, nonce: str, mac: str, secret: bytes):
    """先正常握手拿一个新 nonce，再拿旧 nonce 去签，必须被拒。"""
    with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
        sock.sendall(b'{"v":1,"t":"hello"}\n')
        read_line(sock)
        sig = hmac.new(secret, f"FINGOLAN-V1|{nonce}|{mac}".encode(), hashlib.sha256).digest()
        body = {"v": 1, "t": "unlock", "nonce": nonce, "mac": mac,
                "sig": base64.b64encode(sig).decode()}
        sock.sendall((json.dumps(body) + "\n").encode())
        return read_line(sock)


def main() -> int:
    port = 47999
    code = subprocess.run([BIN, "code"], capture_output=True, text=True, check=True).stdout.split()[0]
    secret = decode_code(code)
    proc = subprocess.Popen([BIN, "serve", "--dry-run", "--port", str(port)],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(1.2)
    failures = []
    try:
        nonce, result = request(port, secret)
        print("正常解锁 ->", result)
        if not result.get("ok"):
            failures.append("正常签名被拒: %s" % result)

        bad = request(port, secret, tamper=True)[1]
        print("篡改签名 ->", bad)
        if bad.get("ok") or bad.get("reason") != "bad_signature":
            failures.append("篡改签名没被拒: %s" % bad)

        mac = subprocess.run([BIN, "status"], capture_output=True, text=True).stdout.split("\n")[0].split()[-1]
        again = replay(port, nonce, mac, secret)
        print("重放旧 nonce ->", again)
        if again.get("ok"):
            failures.append("重放攻击成功了")

        wrong = request(port, b"\x00" * 10)[1]
        print("错误密钥 ->", wrong)
        if wrong.get("ok"):
            failures.append("错误密钥竟然通过")
    finally:
        proc.terminate()
        try:
            out = proc.communicate(timeout=5)[0]
        except subprocess.TimeoutExpired:
            proc.kill()
            out = ""
    print("--- 服务端日志 ---")
    print(out.strip())
    if failures:
        print("\n失败: " + "; ".join(failures))
        return 1
    print("\n全部通过：正常放行、篡改拒绝、重放拒绝、错密钥拒绝")
    return 0


if __name__ == "__main__":
    sys.exit(main())
