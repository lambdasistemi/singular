"""Check the compiled port against its frozen investigation statements and axioms."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

PROJECT = Path(__file__).resolve().parent
REPOSITORY = PROJECT.parent.parent
STANDARD = {"propext", "Classical.choice", "Quot.sound"}
PRINTER = "Lean.reprStr ConstantInfo.type; default Repr options; Lean 4.27.0"
RENAMES = [
    ("NoPin.ApplicationRequests", "SingularApplicationHeld"),
    ("NoPin.", "SingularApplicationHeld.Assets."),
]


def require(condition, message):
    if not condition:
        raise ValueError("application-held model: " + message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


# Investigation statements restated by design E, each declared in its row with the
# frozen type digest it replaces, the current type, and the reason. No other row
# may carry a restatement, and these two must.
RESTATED = {
    "NoPin.ApplicationRequests.Statements.active_role_never_state",
    "NoPin.ApplicationRequests.Statements.minted_active_never_state",
}


def renamed(text):
    for old, new in RENAMES:
        text = text.replace(old, new)
    return text


def code_only(text):
    """Discard nested Lean comments and strings, preserving token boundaries."""
    result = []
    index = 0
    depth = 0
    while index < len(text):
        if text.startswith("/-", index):
            depth += 1
            index += 2
        elif depth and text.startswith("-/", index):
            depth -= 1
            index += 2
            result.append(" ")
        elif depth:
            index += 1
        elif text.startswith("--", index):
            end = text.find("\n", index)
            index = len(text) if end < 0 else end
            result.append(" ")
        elif text[index] == '"':
            index += 1
            while index < len(text):
                if text[index] == "\\":
                    index += 2
                elif text[index] == '"':
                    index += 1
                    break
                else:
                    index += 1
            result.append(" ")
        else:
            result.append(text[index])
            index += 1
    require(depth == 0, "unterminated Lean comment")
    return "".join(result)


def preflight(statement_stage=False):
    sources = sorted((PROJECT / "lean").rglob("*.lean")) + [PROJECT / "lakefile.lean"]
    require(sources, "empty library source extent")
    for source in sources:
        text = code_only(source.read_text())
        if statement_stage and source.name == "HistoryClaims.lean":
            require(text.count(":= by sorry") == 4, "expected four history proof holes")
            text = text.replace(":= by sorry", ":= by")
        escape = re.search(
            r"\b(sorry|admit|axiom|unsafe|implemented_by|extern|native_decide|ofReduceBool)\b",
            text,
        )
        require(
            not escape, f"library escape in {source.relative_to(PROJECT)}: {escape}"
        )
    record = json.loads((PROJECT / "correspondence.json").read_text())
    require(record["printer"] == PRINTER, f"printer configuration must be {PRINTER}")
    require(
        record["renames"] == [list(pair) for pair in RENAMES], "namespace map changed"
    )
    ledger_bytes = (PROJECT / "investigation-statements.json").read_bytes()
    require(
        digest(ledger_bytes) == record["ledgerSha256"], "investigation ledger changed"
    )
    ledger = json.loads(ledger_bytes)["statements"]
    rows = [
        row for row in record["statements"] if ".HistoryStatements." not in row["name"]
    ]
    require(len(rows) == len(ledger) == 16, "expected sixteen statement rows")
    for key in ("investigationName", "name"):
        require(len({row[key] for row in rows}) == 16, f"duplicate {key}")
    frozen = {row["theorem"]: row for row in ledger}
    require(
        {row["investigationName"] for row in rows} == set(frozen), "source names differ"
    )
    for row in rows:
        old = frozen[row["investigationName"]]
        require(old["status"] == old["proofStatus"] == "PROVED", "source proof debt")
        require(
            row["name"] == renamed(row["investigationName"]), "wrong theorem rename"
        )
        require(
            row["statementSha256"] == old["statementSha256"], "ledger digest differs"
        )
        require(
            digest(row["investigationType"].encode()) == row["statementSha256"],
            f"recorded type digest differs: {row['investigationName']}; printer={PRINTER}",
        )
        restated = row.get("restated")
        if row["investigationName"] in RESTATED:
            require(
                restated is not None,
                f"approved restatement not declared: {row['investigationName']}",
            )
            require(
                digest(restated["currentType"].encode()) == restated["currentSha256"],
                f"restated type digest differs: {row['investigationName']}",
            )
            require(
                restated["previousSha256"] == row["statementSha256"]
                and restated["currentSha256"] != row["statementSha256"],
                f"restatement does not replace the frozen type: {row['investigationName']}",
            )
            require(restated["reason"].strip(), "restatement without a reason")
        else:
            require(
                restated is None,
                f"undeclared restatement: {row['investigationName']}",
            )
    print(
        f"PASS source binding: {len(rows)} distinct compiled types; escape scan {len(sources)} files"
    )
    import history_check

    history_check.preflight()
    import reader_check

    reader_check.preflight()
    import state_application_check

    state_application_check.preflight()
    return rows


def compiled(report, statement_stage=False):
    rows = preflight(statement_stage)
    text = report.read_text()
    statements = []
    for line in text.splitlines():
        if line.startswith('{"statement":'):
            statements.append(json.loads(line))
    require(
        len(statements) == 16, "compiled statement report must contain sixteen records"
    )
    observed = {row["statement"]: row["type"] for row in statements}
    require(len(observed) == 16, "duplicate compiled statement")
    require(
        set(observed) == {row["name"] for row in rows},
        "compiled statement extent differs",
    )
    for row in rows:
        require(
            observed[row["name"]]
            == row.get("restated", {}).get("currentType", row["investigationType"]),
            f"compiled statement differs: {row['name']}; printer={PRINTER}",
        )
    axioms = {}
    for name, dependencies in re.findall(
        r"'([^']+)' depends on axioms: \[([^\]]*)\]", text
    ):
        require(name not in axioms, f"duplicate axiom report: {name}")
        axioms[name] = set(re.findall(r"[A-Za-z_][A-Za-z0-9_.]*", dependencies))
    for name in re.findall(r"'([^']+)' does not depend on any axioms", text):
        require(name not in axioms, f"duplicate axiom report: {name}")
        axioms[name] = set()
    require(set(axioms) == set(observed), "axiom report extent differs")
    for name, dependencies in axioms.items():
        require(
            dependencies <= STANDARD,
            f"untrusted axioms for {name}: {sorted(dependencies)}",
        )
    print("PASS compiled correspondence and standard-axiom audit: sixteen statements")
    import history_check

    records = [json.loads(line) for line in text.splitlines() if line.startswith("{")]
    history_check.compiled(records, statement_stage)
    import state_application_check

    state_application_check.compiled(records)
    import reader_check

    reader_check.compiled(report)


def controls():
    """Each scratch defect runs the same recipe and fails before recursive controls."""
    with tempfile.TemporaryDirectory(prefix="singular-application-held-") as temporary:
        baseline = Path(temporary) / "baseline"
        baseline.mkdir()
        for name in ("lean", ".lake"):
            original = REPOSITORY / name
            if original.exists():
                shutil.copytree(original, baseline / name)
        for name in (
            "justfile",
            "lean-toolchain",
            "lakefile.toml",
            "lake-manifest.json",
        ):
            original = REPOSITORY / name
            if original.exists():
                shutil.copy2(original, baseline / name)
        shutil.copytree(
            PROJECT,
            baseline / "models/singular-application-held",
            ignore=shutil.ignore_patterns("__pycache__"),
        )
        for label, diagnostic in (
            ("dropped-premise", "compiled statement differs"),
            ("recorded-type", "recorded type digest differs"),
            ("unreferenced-hole", "library escape"),
            ("history-definition", "frozen history closure changed"),
            ("history-row-dropped", "expected four history statements"),
            ("state-application-type", "approved state application type map changed"),
            ("restated-current-drift", "restated type digest differs"),
            ("restated-previous-drift", "recorded type digest differs"),
            (
                "reader-inventory-stale-row",
                "reader inventory names a statement that does not exist",
            ),
            ("reader-inventory-missing-branch", "reader inventory omits a statement"),
        ):
            scratch = Path(temporary) / label
            shutil.copytree(baseline, scratch)
            project = scratch / "models/singular-application-held"
            if label == "dropped-premise":
                path = project / "lean/SingularApplicationHeld/Statements.lean"
                text = path.read_text()
                start = text.index("theorem registration_effects ")
                end = text.index("theorem termination_effects ", start)
                block = text[start:end]
                premise = (
                    "    (_case : q.surface = .registration ∧ caseShape q = true) :"
                )
                require(
                    block.count(premise) == 1,
                    "premise control did not identify its edit",
                )
                replacement = block.replace(premise, "    :")
                path.write_text(text[:start] + replacement + text[end:])
                require(path.read_text() != text, "premise control was not applied")
            elif label == "recorded-type":
                path = project / "correspondence.json"
                record = json.loads(path.read_text())
                record["statements"][0]["investigationType"] += " altered"
                path.write_text(json.dumps(record, indent=2) + "\n")
                require(
                    " altered" in path.read_text(), "record control was not applied"
                )
            elif label == "history-definition":
                path = project / "lean/SingularApplicationHeld/HistoryClaims.lean"
                text = path.read_text()
                before = "  world.domain ++ [.active registry.identity key]"
                require(
                    text.count(before) == 1, "history definition edit extent differs"
                )
                path.write_text(
                    text.replace(
                        before, "  id (world.domain ++ [.active registry.identity key])"
                    )
                )
                require(
                    path.read_text() != text, "history definition edit was not applied"
                )
            elif label == "state-application-type":
                path = project / "state-application-statements.json"
                record = json.loads(path.read_text())
                record["statements"][0]["typeSha256"] = "0" * 64
                path.write_text(json.dumps(record, indent=2) + "\n")
                require(
                    "0" * 64 in path.read_text(),
                    "state application control was not applied",
                )
            elif label in {"restated-current-drift", "restated-previous-drift"}:
                path = project / "correspondence.json"
                record = json.loads(path.read_text())
                restated = [row for row in record["statements"] if "restated" in row]
                require(
                    len(restated) == 2, "restatement control found no restated rows"
                )
                if label == "restated-current-drift":
                    restated[0]["restated"]["currentType"] += " altered"
                else:
                    restated[0]["investigationType"] += " altered"
                path.write_text(json.dumps(record, indent=2) + "\n")
            elif label == "reader-inventory-stale-row":
                path = project / "reader-branches.json"
                record = json.loads(path.read_text())
                record["branches"].append(
                    {
                        "branch": "no token; recognised state names another application than the published one",
                        "theorem": "SingularApplicationHeld.ReaderStatements.foreign_application",
                        "answer": "refused foreign application",
                        "proofStatus": "PROVED",
                    }
                )
                path.write_text(json.dumps(record, indent=2) + "\n")
            elif label == "reader-inventory-missing-branch":
                path = project / "reader-neutral-branches.json"
                record = json.loads(path.read_text())
                rows = record["branches"]
                kept = [
                    row
                    for row in rows
                    if not row["theorem"].endswith(".locator_opening_mismatch")
                ]
                require(
                    len(kept) + 1 == len(rows), "inventory control found no branch row"
                )
                record["branches"] = kept
                path.write_text(json.dumps(record, indent=2) + "\n")
            elif label == "history-row-dropped":
                path = project / "correspondence.json"
                record = json.loads(path.read_text())
                rows = record["statements"]
                record["statements"] = rows[:-1]
                require(
                    len(rows) == len(record["statements"]) + 1,
                    "history row edit failed",
                )
                path.write_text(json.dumps(record, indent=2) + "\n")
            else:
                path = project / "lean/Unreferenced.lean"
                path.write_text("theorem unreferenced : True := by sorry\n")
                require(path.exists(), "helper control was not applied")
            result = subprocess.run(
                ["just", "application-held-model"],
                cwd=scratch,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                check=False,
                timeout=300,
            )
            require(
                result.returncode != 0 and diagnostic in result.stdout,
                f"control {label} failed for another reason or survived:\n{result.stdout}",
            )
            if label in {"dropped-premise", "history-definition"}:
                require(
                    "error: Lean exited" not in result.stdout,
                    "premise control did not compile",
                )
            print(
                f"PASS control {label}: exit={result.returncode}, diagnostic={diagnostic}"
            )


def codec_check():
    """The model's byte codec of the state, locator and configuration preimages gives the
    bytes of the shared table of vectors, and a table with one byte changed is refused."""
    table = REPOSITORY / "offchain" / "test" / "fixtures" / "preimage-vectors.json"
    source = PROJECT / "lean" / "PreimageCodecCheck.lean"

    def run(path):
        return subprocess.run(
            [
                "lake",
                "--keep-toolchain",
                "env",
                "lean",
                "--run",
                str(source),
                str(path),
            ],
            cwd=PROJECT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )

    result = run(table)
    require(
        result.returncode == 0,
        "the model codec disagrees with the vector table:\n" + result.stdout,
    )
    for role in ("state", "locator", "configuration"):
        require(
            any(
                f" {role}-" in f" {line.split(None, 1)[1]}"
                for line in result.stdout.splitlines()
                if line.startswith("ok   ")
            ),
            f"no {role} vector was checked",
        )
    print("PASS " + result.stdout.strip().splitlines()[-1])
    data = json.loads(table.read_text())
    changed = False
    for vector in data["vectors"]:
        if vector["role"] == "state":
            text = vector["preimage"]
            vector["preimage"] = text[:-1] + ("0" if text[-1] != "0" else "1")
            changed = True
            break
    require(changed, "the table holds no state vector to plant a fault in")
    with tempfile.TemporaryDirectory() as folder:
        planted = Path(folder) / "planted.json"
        planted.write_text(json.dumps(data))
        refused = run(planted)
    require(
        refused.returncode != 0 and "BAD  state-" in refused.stdout,
        "a state vector with one byte changed was not refused:\n" + refused.stdout,
    )
    print(
        "PASS control: a state vector with one byte changed is refused by the model codec"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--controls", action="store_true")
    parser.add_argument("--statement-stage", action="store_true")
    args = parser.parse_args()
    if args.controls:
        controls()
    elif args.report:
        compiled(args.report, args.statement_stage)
        codec_check()
    else:
        preflight(args.statement_stage)


if __name__ == "__main__":
    main()
