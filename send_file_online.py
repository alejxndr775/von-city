#!/usr/bin/env python3
"""Upload a file to https://online-clipboard.online/send-file-online/ and print the 6-digit code.

Replicates the browser flow (no browser needed):
  1. PUT create_cache_file -> presigned S3 fields + cache_id
  2. POST multipart/form-data to the S3 presigned URL (204 = success)

Example:
  python send_file_online.py von-city.html
  python send_file_online.py von-city.html --verify
  python send_file_online.py some.txt --expiry 1000 --code 409403
"""
from __future__ import annotations

import argparse
import json
import mimetypes
import pathlib
import random
import time
import urllib.error
import urllib.request
import uuid

CREATE_URL = "https://l24oi5dec3tbkwozwngxtnqi7e0ejols.lambda-url.us-west-2.on.aws/create_cache_file"
GET_URL_TMPL = "https://wip7mhydwhcixryqgshs6em4te0nxrks.lambda-url.us-west-2.on.aws/get_cache/online-clipboard/{cid}/{getkey}/{proof}"
GAME_ID = "online-clipboard"
MAX_BYTES = 100 * 1024 * 1024

# Anti-abuse VDF parameters copied from the site's own JS.
PRIME = 432211379112113246928842014508850435796007
ITERATIONS = 3000

FIELD_ORDER = [
    "bucket",
    "X-Amz-Algorithm",
    "X-Amz-Credential",
    "X-Amz-Date",
    "X-Amz-Security-Token",
    "key",
    "Policy",
    "X-Amz-Signature",
]


def create_slot(file_name: str, cache_id: str, expiry: int) -> dict:
    payload = {
        "cache_id": cache_id,
        "game_id": GAME_ID,
        "file_name": file_name,
        "expiry": expiry,
        "st1": 1350,
    }
    req = urllib.request.Request(
        CREATE_URL,
        data=json.dumps(payload).encode(),
        method="PUT",
        headers={"Content-Type": "application/json", "User-Agent": "Mozilla/5.0"},
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode())


def upload_to_s3(presigned_url: str, fields: dict, file_path: pathlib.Path) -> None:
    boundary = "----WebKitFormBoundary" + uuid.uuid4().hex[:16]
    body = b""
    for name in FIELD_ORDER:
        if name in fields:
            body += (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="{name}"\r\n\r\n'
                f"{fields[name]}\r\n"
            ).encode()
    ctype = mimetypes.guess_type(file_path.name)[0] or "application/octet-stream"
    data = file_path.read_bytes()
    body += (
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="file"; filename="{file_path.name}"\r\n'
        f"Content-Type: {ctype}\r\n\r\n"
    ).encode()
    body += data + b"\r\n" + f"--{boundary}--\r\n".encode()
    req = urllib.request.Request(
        presigned_url,
        data=body,
        method="POST",
        headers={
            "Content-Type": f"multipart/form-data; boundary={boundary}",
            "Content-Length": str(len(body)),
            "User-Agent": "Mozilla/5.0",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=180) as r:
            if r.status not in (200, 204):
                raise RuntimeError(f"S3 upload returned HTTP {r.status}")
    except urllib.error.HTTPError as e:
        detail = e.read()[:2000].decode(errors="replace")
        raise RuntimeError(f"S3 upload failed (HTTP {e.code}): {detail}") from e


def compute_proof(cid: str, now_ms: int | None = None) -> tuple[int, int]:
    now_ms = int(time.time() * 1000) if now_ms is None else now_ms
    getkey = now_ms * int(cid)
    e = (PRIME + 1) // 4
    seed = getkey % PRIME
    for _ in range(ITERATIONS):
        seed = pow(seed, e, PRIME)
    return getkey, seed


def verify(cid: str) -> dict:
    getkey, proof = compute_proof(cid)
    url = GET_URL_TMPL.format(cid=cid, getkey=getkey, proof=proof)
    req = urllib.request.Request(url, method="GET", headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode())


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("file", help="File to upload (max 100 MB)")
    ap.add_argument("--expiry", type=int, default=1000, help="Expiry seconds (default: 1000)")
    ap.add_argument("--code", default=None, help="Reuse a fixed 6-digit code (default: random)")
    ap.add_argument("--verify", action="store_true", help="Verify the code via get_cache after upload")
    args = ap.parse_args()

    file_path = pathlib.Path(args.file)
    if not file_path.is_file():
        print(f"ERROR: file not found: {file_path}", flush=True)
        return 1
    size = file_path.stat().st_size
    if size > MAX_BYTES:
        print(f"ERROR: file is {size} bytes, limit is {MAX_BYTES} (100 MB)", flush=True)
        return 1

    cache_id = args.code or str(random.randint(100000, 999999))
    print(f"Requesting slot for {file_path.name} ({size} bytes) code={cache_id} ...", flush=True)
    slot = create_slot(file_path.name, cache_id, args.expiry)
    cache_id = str(slot.get("cache_id", cache_id))
    print(f"Uploading to S3 key={slot['presigned_fields'].get('key')} ...", flush=True)
    upload_to_s3(slot["presigned_url"], slot["presigned_fields"], file_path)
    print(f"Code: {cache_id}  (expires in ~{args.expiry} seconds)", flush=True)

    if args.verify:
        print("Verifying ...", flush=True)
        info = verify(cache_id)
        print(f"get_cache: {info.get('cache_values', info)!r}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
