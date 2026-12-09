"""Bind the statements about the application a state datum names to the compiled model."""

import json

from check import PROJECT, STANDARD, digest, require

# Digest of the canonical map from statement name to compiled type digest.
# Changing a statement, or tampering with the ledger, changes it.
APPROVED_TYPES = "23be3896fc1670dcea4ad6e94d1e91298dcdf62b0768918ce95673b15282efab"
NAMESPACE = "SingularApplicationHeld.StateApplicationStatements."


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def ledger():
    return json.loads((PROJECT / "state-application-statements.json").read_text())


def preflight():
    record = ledger()
    rows = record["statements"]
    require(rows, "state application ledger is empty")
    types = {row["name"]: row["typeSha256"] for row in rows}
    require(len(types) == len(rows), "duplicate state application statement")
    require(
        digest(canonical(types)) == APPROVED_TYPES,
        "approved state application type map changed",
    )
    for row in rows:
        require(
            row["name"].startswith(NAMESPACE),
            "state application name outside its namespace",
        )
        require(row["proofStatus"] == "PROVED", "state application proof debt")
        require(
            set(row["observedAxioms"]) <= STANDARD,
            "state application recorded axiom debt",
        )
    print(f"PASS state application ledger: {len(rows)} statements")
    return record


def compiled(records):
    record = preflight()
    for field, rows in (
        ("stateApplicationStatement", record["statements"]),
        ("stateApplicationSupport", record["support"]),
    ):
        observed = {row[field]: row for row in records if field in row}
        require(
            len(observed) == len([row for row in records if field in row]),
            f"duplicate compiled {field}",
        )
        require(
            set(observed) == {row["name"] for row in rows},
            f"compiled {field} extent differs",
        )
        for row in rows:
            actual = observed[row["name"]]
            require(
                digest(actual["type"].encode()) == row["typeSha256"],
                f"compiled state application type differs: {row['name']}",
            )
            require(
                set(actual["axioms"]) <= STANDARD,
                f"untrusted state application axioms: {row['name']}",
            )
            require(
                set(actual["axioms"]) == set(row["observedAxioms"]),
                f"state application recorded axioms differ: {row['name']}",
            )
    print(
        f"PASS state application compiled types and standard axioms: {len(record['statements'])} statements"
    )
