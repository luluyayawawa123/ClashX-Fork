"""GitHub macOS VM only. Route a single documentation address to a test SOCKS server."""
import json
import os
import pathlib
import socket
import selectors
import subprocess
import sys
import time

if os.environ.get("GITHUB_ACTIONS") != "true" or os.getuid() != 0:
    sys.exit("Only for an ephemeral macOS runner")
base = pathlib.Path(sys.argv[1])
cfg = json.loads((base / "test.json").read_bytes())
tun = cfg["inbounds"][0]
tun["route_address"] = ["192.0.2.123/32", "2001:db8::123/128"]
tun.pop("route_exclude_address")
device = tun["interface_name"]
assert device not in dict(socket.if_nameindex()).values()
with socket.socket() as listener:
    listener.settimeout(8)
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    cfg["outbounds"][1]["server_port"] = listener.getsockname()[1]
    # Simulate the macOS first-run scan taking longer than the old 1 s cutoff.
    proc = subprocess.Popen(["/bin/sh", "-c", 'sleep 2; exec "$1" run -c stdin', "test", base / "sing-box"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        proc.stdin.write(json.dumps(cfg).encode())
        proc.stdin.close()
        deadline = time.monotonic() + 15
        startup = b""
        with selectors.DefaultSelector() as selector:
            selector.register(proc.stdout, selectors.EVENT_READ)
            while b"sing-box started (" not in startup:
                if not selector.select(max(0, deadline - time.monotonic())):
                    sys.exit("TUN readiness timed out")
                chunk = os.read(proc.stdout.fileno(), 4096)
                if not chunk:
                    sys.exit("TUN exited early: " + startup.decode(errors="replace"))
                startup = (startup + chunk)[-8192:]
        assert device in dict(socket.if_nameindex()).values()
        route = subprocess.check_output(["route", "-n", "get", "192.0.2.123"], text=True)
        assert "interface: " + device in route, route
        with socket.create_connection(("192.0.2.123", 80), timeout=6) as browser:
            browser.sendall(b"GET / HTTP/1.1\r\nHost: probe.example.org\r\n\r\n")
            with listener.accept()[0] as upstream:
                upstream.settimeout(6)
                reader = upstream.makefile("rb")
                assert reader.read(2) == b"\x05\x01"
                assert reader.read(1) == b"\x00"
                upstream.sendall(b"\x05\x00")
                assert reader.read(4) == b"\x05\x01\x00\x03"
                assert reader.read(reader.read(1)[0]) == b"probe.example.org"
                assert reader.read(2) == b"\x00\x50"
                upstream.sendall(b"\x05\x00\x00\x01\x7f\x00\x00\x01\x12\x34")
                assert reader.readline().startswith(b"GET / ")
                upstream.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK")
                assert browser.makefile("rb").readline().startswith(b"HTTP/1.1 200")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=6)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
    assert device not in dict(socket.if_nameindex()).values()
    print("TUN to SOCKS5 domain routing, response and teardown passed")
