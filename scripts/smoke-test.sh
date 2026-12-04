#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 <image-ref> <expected-tailscale-version>" >&2
  exit 1
fi

IMAGE="$1"
EXPECTED_VERSION="$2"
EXPECTED_PREFIX="${EXPECTED_VERSION#v}-"

version=$(docker run --rm "$IMAGE" -version 2>&1 | tr -d '\r')
case "$version" in
  "${EXPECTED_PREFIX}"*)
    printf 'version check passed: %s\n' "$version"
    ;;
  *)
    printf 'unexpected derper version: %s (expected prefix %s)\n' "$version" "$EXPECTED_PREFIX" >&2
    exit 1
    ;;
esac

help_output=$(docker run --rm "$IMAGE" -h 2>&1 || true)
for flag in \
  -a \
  -http-port \
  -hostname \
  -c \
  -stun-port \
  -verify-client-url \
  -verify-client-url-fail-open; do
  if ! grep -Fq -- "$flag" <<<"$help_output"; then
    printf 'missing required derper flag in -h output: %s\n' "$flag" >&2
    exit 1
  fi
done
printf 'flag check passed: all 7 production flags present\n'

container_id=""
cleanup() {
  if [[ -n "$container_id" ]]; then
    docker rm -f "$container_id" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

container_id=$(docker run -d \
  --read-only \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  --user 65532:65532 \
  --tmpfs /var/lib/derper:rw,noexec,nosuid,size=16m \
  -p 127.0.0.1::8080/tcp \
  -p 127.0.0.1::3478/udp \
  "$IMAGE" \
  -a=:8080 \
  -http-port=-1 \
  -hostname=derp.nokiy.net \
  -c=/var/lib/derper/config.json \
  -stun-port=3478 \
  -verify-client-url=https://127.0.0.1:1/verify \
  -verify-client-url-fail-open=false)

http_mapping=$(docker port "$container_id" 8080/tcp | head -n1)
stun_mapping=$(docker port "$container_id" 3478/udp | head -n1)
http_port="${http_mapping##*:}"
stun_port="${stun_mapping##*:}"

if [[ -z "$http_port" || -z "$stun_port" ]]; then
  echo "failed to resolve published container ports" >&2
  docker logs "$container_id" >&2 || true
  exit 1
fi

if ! python3 - "$http_port" "$stun_port" <<'PY'
import http.client
import os
import socket
import struct
import sys
import time
import zlib

http_port = int(sys.argv[1])
stun_port = int(sys.argv[2])

# 1. HTTP/1.1 GET /derp/probe -> 200 (retry up to 15s for startup)
deadline = time.monotonic() + 15.0
last_err = None
while time.monotonic() < deadline:
    try:
        conn = http.client.HTTPConnection("127.0.0.1", http_port, timeout=2)
        conn.request("GET", "/derp/probe", headers={"Host": "derp.nokiy.net"})
        resp = conn.getresponse()
        resp.read()
        conn.close()
        if resp.status == 200:
            break
        last_err = f"unexpected status {resp.status}"
    except Exception as exc:
        last_err = str(exc)
    time.sleep(0.25)
else:
    raise SystemExit(f"/derp/probe failed: {last_err}")
print("GET /derp/probe -> 200 OK")

# 2. HTTP/1.1 GET /generate_204 -> 204
conn = http.client.HTTPConnection("127.0.0.1", http_port, timeout=5)
conn.request("GET", "/generate_204", headers={"Host": "derp.nokiy.net"})
resp = conn.getresponse()
resp.read()
conn.close()
if resp.status != 204:
    raise SystemExit(f"/generate_204 returned {resp.status}, expected 204")
print("GET /generate_204 -> 204 No Content")

# 3. Raw TCP HTTP/1.1 Upgrade: DERP -> 101 Switching Protocols
with socket.create_connection(("127.0.0.1", http_port), timeout=5) as sock:
    req = (
        "GET /derp HTTP/1.1\r\n"
        "Host: derp.nokiy.net\r\n"
        "Connection: Upgrade\r\n"
        "Upgrade: DERP\r\n"
        "\r\n"
    ).encode("ascii")
    sock.sendall(req)
    buf = b""
    while b"\r\n\r\n" not in buf:
        chunk = sock.recv(4096)
        if not chunk:
            break
        buf += chunk
    status_line = buf.split(b"\r\n", 1)[0].decode("ascii", errors="replace")
    if not status_line.startswith("HTTP/1.1 101 "):
        raise SystemExit(f"Upgrade: DERP returned {status_line!r}, expected HTTP/1.1 101")
    print(f"Upgrade: DERP -> {status_line}")

# 4. Raw UDP Tailscale STUN Binding Request -> valid Binding Success Response
txid = os.urandom(12)
magic_cookie = b"\x21\x12\xa4\x42"
software = b"tailnode"
attr_software = struct.pack("!HH", 0x8022, len(software)) + software
payload_len = len(attr_software) + 8
body = struct.pack("!HH", 0x0001, payload_len) + magic_cookie + txid + attr_software
fp = (zlib.crc32(body) & 0xFFFFFFFF) ^ 0x5354554E
stun_req = body + struct.pack("!HHI", 0x8028, 4, fp)

with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
    udp.settimeout(5.0)
    udp.sendto(stun_req, ("127.0.0.1", stun_port))
    data, _ = udp.recvfrom(4096)

if len(data) < 20:
    raise SystemExit(f"STUN response too short: {len(data)} bytes")
msg_type, msg_len = struct.unpack("!HH", data[:4])
if msg_type != 0x0101:
    raise SystemExit(f"unexpected STUN message type: 0x{msg_type:04x}")
if data[4:8] != magic_cookie:
    raise SystemExit("STUN magic cookie mismatch")
if data[8:20] != txid:
    raise SystemExit("STUN transaction ID mismatch")
if len(data) != 20 + msg_len:
    raise SystemExit(f"STUN length mismatch: header={msg_len}, actual={len(data) - 20}")
print(f"STUN Binding Request -> 0x0101 Success ({len(data)} bytes)")
PY
then
  docker logs "$container_id" >&2 || true
  exit 1
fi
