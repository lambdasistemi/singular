#!/usr/bin/env python3
"""Render the compatibility record from the packaged release table.

Obligation: the check and the controls are run by docs-check in the documentation
job. Every row of the record is computed from the packaged release table and from
the packaged deployment blueprint, never typed. The rows are kept in one file the
page is rendered from and the off-chain tests read, so the page and the library's
serving answer are compared on the same rows.

The record names no release of its own: the package's own contract is the applied
state policy of the table row whose application policy is the request validator of
the packaged blueprint, so the record stays valid when the release pull request
changes the version.
"""

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

TABLE = "offchain/data/contracts/state-contracts.json"
ROWS = "docs/compatibility.rows.json"
PAGE = "docs/compatibility.md"
REQUEST_VALIDATOR = "open_datum_requests.open_datum_requests.spend"
STATE_VALIDATOR = "singular_state.singular_state.spend"
RELEASE_PAGE = "https://github.com/lambdasistemi/singular/releases/tag/"
BUNDLE_RULES = "tools/release_bundles.sh"
WITHOUT_TABLE = re.compile(r'^LAST_WITHOUT_CONTRACT_TABLE="(\d+\.\d+\.\d+)"$', re.M)
HASH = re.compile(r"[0-9a-f]{56}")
TAG = re.compile(r"v(\d+)\.(\d+)\.(\d+)")


# ---------------------------------------------------------------------------
# Applying the hash of the state validator to the request validator.
#
# The state script takes no parameter and the request validator is parameterised
# by its hash, so the policy of the application is the hash of the request
# validator with that hash applied. The tool applies it the way the ledger
# libraries do (decode, apply, encode again with the canonical encodings of
# constants), and the off-chain tests compare the result with the library.
# ---------------------------------------------------------------------------


class Bits:
    def __init__(self, data):
        self.data = data
        self.pos = 0

    def bit(self):
        byte = self.data[self.pos >> 3]
        value = (byte >> (7 - (self.pos & 7))) & 1
        self.pos += 1
        return value

    def bits(self, n):
        v = 0
        for _ in range(n):
            v = (v << 1) | self.bit()
        return v

    def natural(self):
        value, shift = 0, 0
        while True:
            chunk = self.bits(8)
            value |= (chunk & 0x7F) << shift
            shift += 7
            if not chunk & 0x80:
                return value

    def filler(self):
        while self.bit() == 0:
            pass

    def bytestring(self):
        self.filler()
        total = 0
        while True:
            n = self.bits(8)
            if n == 0:
                return
            self.pos += 8 * n
            total += n


def type_tree(tags):
    tag = tags.pop(0)
    if tag == 7:
        constructor = type_tree(tags)
        argument = type_tree(tags)
        return ("app", constructor, argument)
    return ("base", tag)


def cbor_bytes(raw):
    n = len(raw)
    if n < 24:
        head = bytes([0x40 | n])
    elif n < 256:
        head = bytes([0x58, n])
    elif n < 65536:
        head = bytes([0x59]) + n.to_bytes(2, "big")
    else:
        head = bytes([0x5A]) + n.to_bytes(4, "big")
    return head + raw


def unwrap(wrapped):
    first = wrapped[0]
    if first >> 5 != 2:
        raise ValueError("compiled code is not a CBOR byte string")
    info = first & 0x1F
    if info < 24:
        return wrapped[1 : 1 + info]
    width = {24: 1, 25: 2, 26: 4}[info]
    n = int.from_bytes(wrapped[1 : 1 + width], "big")
    return wrapped[1 + width : 1 + width + n]


def unwrap(wrapped):
    first = wrapped[0]
    if first >> 5 != 2:
        raise ValueError("compiled code is not a CBOR byte string")
    info = first & 0x1F
    if info < 24:
        return wrapped[1 : 1 + info]
    width = {24: 1, 25: 2, 26: 4}[info]
    n = int.from_bytes(wrapped[1 : 1 + width], "big")
    return wrapped[1 + width : 1 + width + n]


# ---- Plutus Data CBOR: decode any definite/indefinite form, encode as the ledger libraries do -----------------
def cbor_read(data, pos):
    first = data[pos]
    major, info = first >> 5, first & 0x1F
    pos += 1
    if info < 24:
        arg = info
    elif info in (24, 25, 26, 27):
        width = 1 << (info - 24)
        arg = int.from_bytes(data[pos : pos + width], "big")
        pos += width
    elif info == 31:
        arg = None
    else:
        raise ValueError("cbor additional information")
    if major == 0:
        return ("int", arg), pos
    if major == 1:
        return ("int", -1 - arg), pos
    if major == 2:
        if arg is None:
            chunks = b""
            while data[pos] != 0xFF:
                chunk, pos = cbor_read(data, pos)
                chunks += chunk[1]
            return ("bytes", chunks), pos + 1
        return ("bytes", data[pos : pos + arg]), pos + arg
    if major in (4, 5):
        items = []
        if arg is None:
            while data[pos] != 0xFF:
                item, pos = cbor_read(data, pos)
                items.append(item)
            pos += 1
        else:
            count = arg * (2 if major == 5 else 1)
            for _ in range(count):
                item, pos = cbor_read(data, pos)
                items.append(item)
        if major == 5:
            items = [(items[i], items[i + 1]) for i in range(0, len(items), 2)]
            return ("map", items), pos
        return ("list", items), pos
    if major == 6:
        item, pos = cbor_read(data, pos)
        if arg in (2, 3) and item[0] == "bytes":
            value = int.from_bytes(item[1], "big")
            return ("int", value if arg == 2 else -1 - value), pos
        if 121 <= arg <= 127:
            return ("constr", arg - 121, item[1]), pos
        if 1280 <= arg <= 1400:
            return ("constr", arg - 1280 + 7, item[1]), pos
        if arg == 102:
            return ("constr", item[1][0][1], item[1][1][1]), pos
        raise ValueError("cbor tag")
    raise ValueError("cbor major")


def head(major, n):
    if n < 24:
        return bytes([major << 5 | n])
    if n < 256:
        return bytes([major << 5 | 24, n])
    if n < 65536:
        return bytes([major << 5 | 25]) + n.to_bytes(2, "big")
    if n < 2**32:
        return bytes([major << 5 | 26]) + n.to_bytes(4, "big")
    return bytes([major << 5 | 27]) + n.to_bytes(8, "big")


def encode_bytes(b):
    if len(b) <= 64:
        return head(2, len(b)) + b
    out = b"\x5f"
    for i in range(0, len(b), 64):
        c = b[i : i + 64]
        out += head(2, len(c)) + c
    return out + b"\xff"


def encode_list(items):
    if not items:
        return b"\x80"
    return b"\x9f" + b"".join(encode_data(i) for i in items) + b"\xff"


def encode_data(d):
    kind = d[0]
    if kind == "int":
        n = d[1]
        if 0 <= n < 2**64:
            return head(0, n)
        if -(2**64) <= n < 0:
            return head(1, -1 - n)
        raw = (n if n >= 0 else -1 - n)
        raw = raw.to_bytes(max(1, (raw.bit_length() + 7) // 8), "big")
        return head(6, 2 if n >= 0 else 3) + encode_bytes(raw)
    if kind == "bytes":
        return encode_bytes(d[1])
    if kind == "list":
        return encode_list(d[1])
    if kind == "map":
        return head(5, len(d[1])) + b"".join(encode_data(k) + encode_data(v) for k, v in d[1])
    if kind == "constr":
        index, fields = d[1], d[2]
        if index < 7:
            tag = head(6, 121 + index)
        elif index < 128:
            tag = head(6, 1280 + index - 7)
        else:
            return head(6, 102) + head(4, 2) + head(0, index) + encode_list(fields)
        return tag + encode_list(fields)
    raise ValueError(kind)


def canonical_data(raw):
    value, end = cbor_read(raw, 0)
    if end != len(raw):
        raise ValueError("trailing cbor")
    return encode_data(value)


# ---- the transcoder ---------------------------------------------------------------------------------------------
class Out:
    def __init__(self):
        self.bits = []

    def put(self, value, n):
        for k in range(n - 1, -1, -1):
            self.bits.append((value >> k) & 1)

    def filler(self):
        while (len(self.bits) + 1) % 8 != 0:
            self.bits.append(0)
        self.bits.append(1)

    def bytestring(self, raw):
        self.filler()
        for i in range(0, len(raw), 255):
            chunk = raw[i : i + 255]
            self.put(len(chunk), 8)
            for byte in chunk:
                self.put(byte, 8)
        self.put(0, 8)


def read_bytes(bits):
    bits.filler()
    out = b""
    while True:
        n = bits.bits(8)
        if n == 0:
            return out
        out += bytes(bits.bits(8) for _ in range(n))


def copy_natural(bits, out):
    while True:
        chunk = bits.bits(8)
        out.put(chunk, 8)
        if not chunk & 0x80:
            return


def copy_value(bits, out, tree):
    if tree[0] == "base":
        tag = tree[1]
        if tag == 0:
            copy_natural(bits, out)
        elif tag in (1, 2, 9, 10, 11):
            out.bytestring(read_bytes(bits))
        elif tag == 8:
            out.bytestring(canonical_data(read_bytes(bits)))
        elif tag == 3:
            pass
        elif tag == 4:
            out.put(bits.bit(), 1)
        else:
            raise ValueError(tag)
        return
    constructor, argument = tree[1], tree[2]
    if constructor == ("base", 5):
        while True:
            more = bits.bit()
            out.put(more, 1)
            if not more:
                return
            copy_value(bits, out, argument)
    elif constructor[0] == "app" and constructor[1] == ("base", 6):
        copy_value(bits, out, constructor[2])
        copy_value(bits, out, argument)
    else:
        raise ValueError(tree)


def copy_term(bits, out):
    tag = bits.bits(4)
    out.put(tag, 4)
    if tag == 0:
        copy_natural(bits, out)
    elif tag in (1, 5, 2):
        copy_term(bits, out)
    elif tag == 3:
        copy_term(bits, out)
        copy_term(bits, out)
    elif tag == 4:
        tags = []
        while bits.bit() == 1:
            out.put(1, 1)
            t = bits.bits(4)
            out.put(t, 4)
            tags.append(t)
        out.put(0, 1)
        copy_value(bits, out, type_tree(list(tags)))
    elif tag == 6:
        pass
    elif tag == 7:
        out.put(bits.bits(7), 7)
    elif tag == 8:
        copy_natural(bits, out)
        copy_list(bits, out)
    elif tag == 9:
        copy_term(bits, out)
        copy_list(bits, out)
    else:
        raise ValueError(tag)


def copy_list(bits, out):
    while True:
        more = bits.bit()
        out.put(more, 1)
        if not more:
            return
        copy_term(bits, out)


def apply_bytes(compiled_hex, parameter):
    bits = Bits(unwrap(bytes.fromhex(compiled_hex)))
    out = Out()
    for _ in range(3):
        copy_natural(bits, out)
    out.put(3, 4)
    copy_term(bits, out)
    out.put(4, 4)
    out.put(0b11000, 5)
    out.put(0, 1)
    out.bytestring(canonical_data(encode_bytes(parameter)))
    out.filler()
    packed = bytes(
        int("".join(str(b) for b in out.bits[i : i + 8]), 2) for i in range(0, len(out.bits), 8)
    )
    return cbor_bytes(packed)


def script_hash_v3(wrapped):
    """The hash of a Plutus V3 script given as its serialised bytes."""
    return hashlib.blake2b(b"\x03" + wrapped, digest_size=28).hexdigest()


class Refusal(Exception):
    """The table, the blueprint, the rows or the page do not meet the rule."""


def require(condition, message):
    if not condition:
        raise Refusal(message)


def version(tag):
    found = TAG.fullmatch(tag)
    require(found, f"{tag} is not a release tag of the form v1.2.3")
    return tuple(int(part) for part in found.groups())


def read_file(path, what):
    path = Path(path)
    require(path.is_file(), f"{what} is missing: {path}")
    return path.read_bytes()


def read_table(root):
    raw = read_file(Path(root) / TABLE, "the release table")
    try:
        table = json.loads(raw)
    except ValueError as error:
        raise Refusal(f"the release table is not JSON: {error}")
    for key in ("rows", "applications", "left-out"):
        require(isinstance(table.get(key), list), f"the release table has no {key}")
    return raw, table


def read_last_release_without_the_table(root):
    """The last release whose bundles carry no release table, as the bundle rules state it."""
    raw = read_file(Path(root) / BUNDLE_RULES, "the bundle rules").decode()
    found = WITHOUT_TABLE.findall(raw)
    require(
        len(found) == 1,
        f"{BUNDLE_RULES} states {len(found)} limits LAST_WITHOUT_CONTRACT_TABLE, not one",
    )
    return "v" + found[0]


def read_packaged_policy(blueprint):
    """The policy of the application the packaged blueprint carries.

    The state validator takes no parameter and the request validator takes its
    hash, so the application is the request validator with the hash of the state
    validator applied.
    """
    raw = read_file(blueprint, "the packaged blueprint")
    try:
        document = json.loads(raw)
    except ValueError as error:
        raise Refusal(f"the packaged blueprint is not JSON: {error}")

    def one(title):
        found = [v for v in document.get("validators", []) if v.get("title") == title]
        require(
            len(found) == 1,
            f"the packaged blueprint carries {len(found)} validators titled {title}, not one",
        )
        return found[0]

    request = one(REQUEST_VALIDATOR)
    state = one(STATE_VALIDATOR)
    require(
        HASH.fullmatch(request.get("hash", "")),
        "the request validator of the packaged blueprint has no hash",
    )
    require(
        HASH.fullmatch(state.get("hash", "")),
        "the state validator of the packaged blueprint has no hash",
    )
    try:
        code = bytes.fromhex(request["compiledCode"])
        state_code = bytes.fromhex(state["compiledCode"])
    except (KeyError, ValueError):
        raise Refusal("a validator of the packaged blueprint has no compiled code")
    require(
        script_hash_v3(code) == request["hash"],
        "the compiled code of the request validator does not hash to its stated hash",
    )
    require(
        script_hash_v3(state_code) == state["hash"],
        "the compiled code of the state validator does not hash to its stated hash",
    )
    return script_hash_v3(apply_bytes(request["compiledCode"], bytes.fromhex(state["hash"])))


def this_release_contract(table, packaged_policy):
    """The applied state policy the commands of this package derive, or None.

    The commands apply the hash of the packaged state validator to the request
    validator of the packaged blueprint. The row that names that application is the
    one they derive; the off-chain tests recompute its policy with the library's
    own derivation.
    """
    named = [
        row
        for row in table["applications"]
        if row["application-policy"] == packaged_policy
    ]
    require(
        len(named) <= 1,
        "several applied state policies name the packaged application; the record "
        "cannot tell which one the commands derive",
    )
    return named[0]["state-policy"] if named else None


def served_by(table, own, contract):
    """Who serves a registry of this contract: the library's answer, in three kinds.

    The answer of the library for an installed release that is not itself one of
    the releases a row names; the off-chain tests show it is the same whatever the
    installed release is.
    """
    if contract == own:
        return {"kind": "this-release"}
    for row in table["applications"]:
        if row["state-policy"] == contract:
            return earlier(row["singular-releases"])
    for row in table["rows"]:
        if row["state-contract"] == contract:
            return earlier(row["releases"])
    return {"kind": "no-release", "why": "no row holds the contract"}


def earlier(releases):
    if not releases:
        return {"kind": "no-release", "why": "the contract is not released yet"}
    return {"kind": "earlier-release", "release": releases[-1]}


def compute_rows(root, blueprint):
    raw, table = read_table(root)
    packaged = read_packaged_policy(blueprint)
    own = this_release_contract(table, packaged)
    without_table = read_last_release_without_the_table(root)
    carried = {}
    for row in table["rows"]:
        for release in row["releases"]:
            carried.setdefault(release, []).append(row["state-contract"])
    for row in table["applications"]:
        for release in row["singular-releases"]:
            carried.setdefault(release, []).append(row["state-policy"])
    for entry in table["left-out"]:
        carried.setdefault(entry["release"], [])
    for release, contracts in carried.items():
        require(len(contracts) <= 1, f"the release {release} is in more than one row")
    releases = []
    for release in sorted(carried, key=version):
        if carried[release]:
            contract = carried[release][0]
            releases.append(
                {
                    "release": release,
                    "state-contract": contract,
                    "served-by": served_by(table, own, contract),
                }
            )
        else:
            why = next(
                e["reason"] for e in table["left-out"] if e["release"] == release
            )
            releases.append(
                {
                    "release": release,
                    "state-contract": None,
                    "served-by": {"kind": "no-release", "why": why},
                }
            )
    return {
        "table": {"file": TABLE, "sha256": hashlib.sha256(raw).hexdigest()},
        "last-release-without-the-table": without_table,
        "packaged-application-policy": packaged,
        "this-release-contract": own,
        "releases": releases,
        "contracts-without-release": [
            {
                "state-contract": row["state-contract"],
                "served-by": served_by(table, own, row["state-contract"]),
            }
            for row in table["rows"]
            if not row["releases"]
        ],
        "applications": [
            {
                "state-policy": row["state-policy"],
                "application-policy": row["application-policy"],
                "singular-releases": row["singular-releases"],
                "application-releases": row["application-releases"],
                "served-by": served_by(table, own, row["state-policy"]),
            }
            for row in table["applications"]
        ],
    }


def render_rows(rows):
    return json.dumps(rows, indent=2) + "\n"


def release_link(release):
    return f"[{release}]({RELEASE_PAGE}{release})"


def served_cell(served):
    if served["kind"] == "this-release":
        return "this release"
    if served["kind"] == "earlier-release":
        return f"the release {release_link(served['release'])}"
    return "no release is known"


def contract_cell(contract):
    return f"`{contract}`" if contract else "not recorded"


def plural(number, word):
    return f"{number} {word}" + ("" if number == 1 else "s")


def render_page(rows):
    releases = rows["releases"]
    own = rows["this-release-contract"]
    contracts = {r["state-contract"] for r in releases if r["state-contract"]}
    contracts |= {r["state-contract"] for r in rows["contracts-without-release"]}
    here = [r["release"] for r in releases if r["served-by"]["kind"] == "this-release"]
    if own:
        derived = (
            "The commands of this release derive their state contract from the blueprint "
            "they carry. The state validator of that blueprint has a hash, the request "
            "validator with that hash applied has an application policy, and the release "
            "table holds a row for the pair. The state policy of that row is the "
            "contract these commands derive, and it is the state contract of every row "
            "marked as this release."
        )
    else:
        derived = (
            "The release table holds no row for the application policy of the blueprint "
            "this release carries yet, so no row below reads this "
            "release. The row for this release is added to the table after the release "
            "is published."
        )
    lines = [
        "# Which release serves my registry",
        "",
        "As a person with a registry made by some earlier release, you find on this page "
        "which release serves it: this release, an earlier one, or none that is known.",
        "",
        "```mermaid",
        "flowchart TB",
        "    registry[Your registry's state contract] --> derived{The contract these commands derive from their blueprint?}",
        "    derived -->|yes| here[This release serves it]",
        "    derived -->|no| held{A release in the table carries it?}",
        "    held -->|yes| earlier[The newest such release serves it]",
        "    held -->|no| none[No release is known]",
        "```",
        "",
        "The diagram shows the question the rows below answer. A registry is made by "
        "one version of the on-chain code, and its state contract is the hash of that "
        "version's state validator. The commands of this release change the registries "
        "of one state contract, the one they derive from the blueprint they carry. "
        "Given a registry of another contract, a command of this release that changes "
        "it refuses before anything is built and names the release that serves it, or "
        "says that no release is known.",
        "",
        "## How the answer is found",
        "",
        derived,
        "",
        f"Every row is computed from the release table, which the releases after "
        f"{rows['last-release-without-the-table']} carry, and from the blueprint this "
        f"release carries. The releases up to {rows['last-release-without-the-table']} "
        "carry no table, so their commands cannot name a serving release. Registries "
        "made by a release whose contract is recorded are served by the newest "
        "release in the table that carries that contract, unless the contract is the "
        "one these commands derive, which this release serves. A contract that the "
        "table holds with no release has no release that serves it. The record names "
        "no version of its own, so it needs no edit when the version changes.",
        "",
        "| Where the rows come from | Value |",
        "|---|---|",
        f"| The release table, `{rows['table']['file']}`, SHA-256 | `{rows['table']['sha256']}` |",
        f"| Application policy of the request validator with the state validator's hash applied, in the blueprint this release carries | `{rows['packaged-application-policy']}` |",
        f"| State contract these commands derive | {contract_cell(own) if own else 'not in the table yet'} |",
        "",
        "The commands of this release print the same answer. The off-chain test suite "
        "compares each row that has a contract with the answer of the library "
        "function these commands call, and the documentation check refuses a page "
        "that differs from the table.",
        "",
        "## Release by release",
        "",
        f"The table names {plural(len(releases), 'release')} and "
        f"{plural(len(contracts), 'state contract')}. Each release has one row, "
        "oldest first. A release the table leaves out is listed with its reason: "
        "its contract is not recorded, so no release is known to serve its registries.",
        "",
        "| Release | State contract | Registries made by it are served by |",
        "|---|---|---|",
    ]
    for row in releases:
        cell = contract_cell(row["state-contract"])
        if row["state-contract"] is None:
            cell += f": {row['served-by']['why']}"
        lines.append(f"| {row['release']} | {cell} | {served_cell(row['served-by'])} |")
    lines += [
        "",
        f"This release serves the registries of {plural(len(here), 'release')} listed "
        "above."
        if here
        else "No release listed above is read as this release.",
        "",
        "## Contracts with no release",
        "",
    ]
    if rows["contracts-without-release"]:
        lines += [
            "The table also holds state contracts that no release carries. A registry "
            "of one of them was made by code that no release in the table carries, and "
            "no release is known to serve it.",
            "",
            "| State contract | Registries made by it are served by |",
            "|---|---|",
        ]
        for row in rows["contracts-without-release"]:
            lines.append(
                f"| `{row['state-contract']}` | {served_cell(row['served-by'])} |"
            )
    else:
        lines.append("The table holds no state contract without a release.")
    lines += [
        "",
        "## Applications",
        "",
        "A registry is made by a state script and an application. A state script that "
        "takes no parameter has the same policy for every application, and the policy "
        "of an application is the hash of its script with the hash of the state script "
        "applied. The table holds one row for each pair, with the Singular releases "
        "and the application releases that carry it.",
        "",
        "| Applied state policy | Application policy | Singular releases | Application releases | Registries made by it are served by |",
        "|---|---|---|---|---|",
    ]
    for row in rows["applications"]:
        lines.append(
            f"| `{row['state-policy']}` | `{row['application-policy']}` | "
            f"{', '.join(row['singular-releases']) or 'none'} | "
            f"{', '.join(row['application-releases']) or 'none'} | "
            f"{served_cell(row['served-by'])} |"
        )
    lines += [
        "",
        "## Regenerate this page",
        "",
        "Build the packaged blueprint with "
        "`nix build ./applications/open-datum/onchain#open-datum-blueprint -o blueprint`, "
        "run `python3 tools/compatibility_record.py --write --blueprint blueprint` to "
        "regenerate the page and its rows. The documentation check runs "
        "`python3 tools/compatibility_record.py --check` with the packaged blueprint.",
        "",
    ]
    return "\n".join(lines)


def differences(expected, found, key, what):
    """Name the first way two lists of rows differ, by release or contract."""
    expected_keys = [row.get(key) for row in expected]
    found_keys = [row.get(key) for row in found]
    for name in expected_keys:
        require(
            name in found_keys,
            f"{what}: the table names {name} and the committed rows do not",
        )
    for name in found_keys:
        require(
            name in expected_keys,
            f"{what}: the committed rows name {name} and the table does not",
        )
    for left, right in zip(expected, found):
        require(
            left == right,
            f"{what}: the row of {left.get(key)} differs from what the table gives",
        )


def check(root, blueprint):
    root = Path(root)
    computed = compute_rows(root, blueprint)
    committed_raw = read_file(root / ROWS, "the committed rows")
    try:
        committed = json.loads(committed_raw)
    except ValueError as error:
        raise Refusal(f"the committed rows are not JSON: {error}")
    stated = committed.get("last-release-without-the-table")
    require(
        stated == computed["last-release-without-the-table"],
        f"the committed rows state {stated} as the last release without the table, "
        f"and {BUNDLE_RULES} states {computed['last-release-without-the-table']}",
    )
    differences(
        computed["releases"], committed.get("releases", []), "release", "releases"
    )
    differences(
        computed["contracts-without-release"],
        committed.get("contracts-without-release", []),
        "state-contract",
        "contracts without a release",
    )
    differences(
        computed["applications"],
        committed.get("applications", []),
        "state-policy",
        "applications",
    )
    require(
        committed.get("table", {}).get("sha256") == computed["table"]["sha256"],
        "the committed rows were not generated from this release table",
    )
    require(
        committed.get("packaged-application-policy")
        == computed["packaged-application-policy"],
        "the committed rows were not generated from the packaged blueprint",
    )
    require(
        committed.get("this-release-contract") == computed["this-release-contract"],
        "the committed rows name another contract for this release than the packaged blueprint gives",
    )
    require(
        committed_raw.decode() == render_rows(computed),
        "the committed rows differ from what the table gives",
    )
    page = read_file(root / PAGE, "the page").decode()
    require(
        page == render_page(committed),
        "the page differs from the rows it is rendered from",
    )
    return computed


def write(root, blueprint):
    root = Path(root)
    rows = compute_rows(root, blueprint)
    (root / ROWS).write_text(render_rows(rows))
    (root / PAGE).write_text(render_page(rows))
    return rows


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--write", action="store_true")
    parser.add_argument("--root", default=".")
    parser.add_argument("--blueprint", required=True)
    arguments = parser.parse_args(argv)
    try:
        rows = (write if arguments.write else check)(
            arguments.root, arguments.blueprint
        )
    except Refusal as refusal:
        print(f"compatibility record: {refusal}", file=sys.stderr)
        return 1
    here = sum(1 for r in rows["releases"] if r["served-by"]["kind"] == "this-release")
    print(
        f"compatibility record: {len(rows['releases'])} releases, "
        f"{len(rows['applications'])} applications, {here} read as this release"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
