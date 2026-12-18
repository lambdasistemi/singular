"""Record the producing transactions of listed outputs, read only.

One POST to the public preprod service's tx_cbor call per transaction id,
one request at a time, no token. Each answer is written in the recording
format the registry's recorded exchanges use, after a check that the hash
of the transaction body the answer carries equals the id it was requested
for; a transaction that fails the check is not written and ends the run.

usage: record_tx_cbor.py URL SCHEMA-REVISION IDS-FILE OUT-DIRECTORY
"""

import datetime
import gzip
import hashlib
import json
import pathlib
import sys
import time
import urllib.request


def skip(b, i):
    """The position after the CBOR item that starts at i."""
    major, info = b[i] >> 5, b[i] & 31
    i += 1
    if info < 24:
        arg = info
    elif info < 28:
        width = 1 << (info - 24)
        arg = int.from_bytes(b[i : i + width], "big")
        i += width
    elif info == 31:
        arg = None
    else:
        raise ValueError("reserved additional information")
    if major in (0, 1) or major == 7:
        if arg is None and major == 7:
            raise ValueError("a break outside an indefinite item")
        return i
    if major in (2, 3):
        if arg is not None:
            return i + arg
        while b[i] != 0xFF:
            i = skip(b, i)
        return i + 1
    if major == 6:
        return skip(b, i)
    count = arg if major == 4 else None if arg is None else 2 * arg
    if count is None:
        while b[i] != 0xFF:
            i = skip(b, i)
        return i + 1
    for _ in range(count):
        i = skip(b, i)
    return i


def body_hash(cbor):
    """The blake2b-256 of the body, the first element of a transaction."""
    if cbor[0] != 0x84:
        raise ValueError("not a transaction of four elements")
    return hashlib.blake2b(cbor[1 : skip(cbor, 1)], digest_size=32).hexdigest()


def read(url, tx):
    request = urllib.request.Request(
        url + "/tx_cbor",
        data=json.dumps({"_tx_hashes": [tx]}, separators=(",", ":")).encode(),
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Accept-Encoding": "gzip",
        },
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        raw = response.read()
        headers = [[k.lower(), v] for k, v in response.getheaders()]
        status = response.status
    if dict(headers).get("content-encoding") == "gzip":
        raw = gzip.decompress(raw)
    return status, headers, raw.decode()


def main(url, revision, ids_file, out):
    out = pathlib.Path(out)
    ids = pathlib.Path(ids_file).read_text().split()
    for n, tx in enumerate(ids, 1):
        at = datetime.datetime.now(datetime.timezone.utc)
        status, headers, body = read(url, tx)
        rows = json.loads(body)
        ok = (
            status == 200
            and len(rows) == 1
            and rows[0]["tx_hash"] == tx
            and body_hash(bytes.fromhex(rows[0]["cbor"])) == tx
        )
        print(
            f"{n:2d}/{len(ids)} {tx} status={status} bytes={len(body)} "
            f"body-hash-equals-id={ok}",
            flush=True,
        )
        if not ok:
            sys.exit(f"{tx}: the answer does not carry the transaction asked for")
        recording = {
            "answer": {"body": body, "headers": headers, "status": status},
            "recorded_at": at.strftime("%Y-%m-%dT%H:%M:%S.%fZ"),
            "request": {
                "body": {"json": {"_tx_hashes": [tx]}},
                "call": "tx_cbor",
                "method": "POST",
                "path": "/tx_cbor",
                "query": [],
            },
            "schema_revision": revision,
            "sha256": hashlib.sha256(body.encode()).hexdigest(),
        }
        target = out / f"tx_cbor-{tx[:16]}.json"
        if target.exists():
            sys.exit(f"{target} exists: recordings are never overwritten")
        target.write_text(json.dumps(recording, indent=4, sort_keys=True))
        time.sleep(1)


if __name__ == "__main__":
    main(*sys.argv[1:5])
