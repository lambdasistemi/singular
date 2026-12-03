"""Bind private fixture processes before signalling; never select by broad pkill."""

import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import time


def identity(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return {
        "pid": pid,
        "start_ticks": fields[19],
        "parent": int(fields[1]),
        "state": fields[0],
    }


def observe(pid):
    base = Path(f"/proc/{pid}")
    record = identity(pid)
    record.update(
        executable=str((base / "exe").resolve(strict=True)),
        cwd=str((base / "cwd").resolve(strict=True)),
        arguments=(base / "cmdline").read_bytes().decode().rstrip("\0").split("\0"),
    )
    return record


def descendant(pid, parent):
    while pid > 1:
        if pid == parent:
            return True
        pid = observe(pid)["parent"]
    return False


def is_owned_node(record, config, socket, owner, descends=descendant):
    """Whether one observed process is exactly the node of the named run.

    All of these hold: the executable is a cardano-node, it was started as `run`,
    its --config and --socket-path are exactly the given ones, and it descends
    from the owner. A node of any other run, or of another owner, fails one.
    """
    args = record["arguments"]
    return (
        Path(record["executable"]).name == "cardano-node"
        and args[1:2] == ["run"]
        and any(args[i : i + 2] == ["--config", config] for i in range(len(args)))
        and any(args[i : i + 2] == ["--socket-path", socket] for i in range(len(args)))
        and descends(record["pid"], owner)
    )


def find_node(config, socket, owner):
    matches = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            record = observe(int(entry.name))
            if is_owned_node(record, config, socket, owner):
                matches.append(record)
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            continue
    if len(matches) != 1:
        raise RuntimeError(f"expected one exact owned node, found {len(matches)}")
    return matches[0]


# The launcher allocates a fresh `cardano-e2e-<hex>` directory under its
# TMPDIR for every run (older ones used a fixed `cardano-e2e`).
RUN_DIRECTORY = re.compile(r"cardano-e2e(-[0-9a-f]+)?")


def owned_run_directory(work, socket):
    """The run directory the launcher allocated under the fixture's own TMPDIR.

    It is found from the socket the launcher published: the socket's directory
    must be a direct child of `work` with the launcher's naming, and nothing
    else is accepted.
    """
    run = Path(os.path.abspath(socket)).parent
    if run.parent != Path(os.path.abspath(work)) or not RUN_DIRECTORY.fullmatch(
        run.name
    ):
        raise RuntimeError(
            f"the node socket {socket} is not in a run directory of {work}"
        )
    return run


def find_owned_node(work, socket, owner):
    """The one node of the run whose socket is `socket`, started by `owner`."""
    return find_node(
        str(owned_run_directory(work, socket) / "node-config.json"), socket, owner
    )


def controls():
    """Controls of the node lookup that need no chain; each must be able to fail."""
    work = "/tmp/fixture-work"
    # the run directory: this launcher's naming is accepted, anything else is not
    for socket in (
        f"{work}/cardano-e2e-1a2b3c/node.sock",
        f"{work}/cardano-e2e/node.sock",
    ):
        assert owned_run_directory(work, socket) == Path(socket).parent, socket
    for socket in (
        f"{work}/elsewhere/node.sock",
        f"{work}/nested/cardano-e2e-1a2b/node.sock",
        "/tmp/other/cardano-e2e-1a2b/node.sock",
        f"{work}/cardano-e2e-zz/node.sock",
        f"{work}/cardano-e2e-1a2b-extra/node.sock",
    ):
        try:
            owned_run_directory(work, socket)
        except RuntimeError:
            continue
        raise AssertionError(f"a foreign run directory was accepted: {socket}")
    # the process: exactly the node of the named run, and only it
    run = f"{work}/cardano-e2e-1a2b3c"
    config = f"{run}/node-config.json"
    socket = f"{run}/node.sock"
    exact = {
        "pid": 4242,
        "executable": "/nix/store/x-cardano-node/bin/cardano-node",
        "arguments": [
            "cardano-node",
            "run",
            "--config",
            config,
            "--socket-path",
            socket,
        ],
    }
    yes = lambda pid, owner: True  # noqa: E731
    no = lambda pid, owner: False  # noqa: E731
    assert is_owned_node(exact, config, socket, 1, descends=yes)
    unrelated = {
        "another run's config": dict(
            exact,
            arguments=[
                "cardano-node",
                "run",
                "--config",
                f"{work}/cardano-e2e-ffff/node-config.json",
                "--socket-path",
                socket,
            ],
        ),
        "another run's socket": dict(
            exact,
            arguments=[
                "cardano-node",
                "run",
                "--config",
                config,
                "--socket-path",
                f"{work}/cardano-e2e-ffff/node.sock",
            ],
        ),
        "not a cardano-node": dict(exact, executable="/nix/store/x-sleep/bin/sleep"),
        "not started as run": dict(
            exact,
            arguments=[
                "cardano-node",
                "version",
                "--config",
                config,
                "--socket-path",
                socket,
            ],
        ),
    }
    for name, record in unrelated.items():
        assert not is_owned_node(record, config, socket, 1, descends=yes), name
    assert not is_owned_node(exact, config, socket, 1, descends=no), (
        "another owner's node"
    )
    # descent is real: a child descends from this process, this process not from it
    child = subprocess.Popen(["sleep", "30"])
    try:
        assert descendant(child.pid, os.getpid())
        assert not descendant(os.getpid(), child.pid)
    finally:
        child.kill()
        child.wait()
    # nothing on the host answers to a run directory that is not this fixture's
    try:
        find_node(config, socket, os.getpid())
    except RuntimeError as error:
        assert "found 0" in str(error), error
    else:
        raise AssertionError("a node was found for a run that does not exist")


def stop(record, kind, seconds, child_owner=None):
    pid = record["pid"]
    try:
        descriptor = os.pidfd_open(pid)
    except ProcessLookupError:
        return
    try:
        try:
            fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        except FileNotFoundError:
            return
        if fields[19] == record["start_ticks"] and fields[0] == "Z":
            return
        current = identity(pid) if child_owner is not None else observe(pid)
        # A direct acquiring child may exec before readiness. Its owner
        # binds start identity immediately; all other callers bind the full
        # frozen executable identity. The pidfd always targets that process.
        required = (
            ("start_ticks",)
            if child_owner is not None
            else ("start_ticks", "executable", "cwd", "arguments")
        )
        for field in required:
            if current[field] != record[field]:
                raise RuntimeError(f"process identity changed: {pid} {field}")
        if child_owner is not None and current["parent"] != child_owner:
            raise RuntimeError("process is no longer the exact direct owned child")
        signal.pidfd_send_signal(descriptor, getattr(signal, "SIG" + kind))
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
                if fields[19] != record["start_ticks"] or fields[0] == "Z":
                    return
            except FileNotFoundError:
                return
            time.sleep(0.05)
        raise TimeoutError(f"owned process {pid} did not stop after {kind}")
    finally:
        os.close(descriptor)


def gone(record):
    try:
        fields = (
            Path(f"/proc/{record['pid']}/stat").read_text().rsplit(")", 1)[1].split()
        )
    except FileNotFoundError:
        return True
    return fields[19] != record["start_ticks"] or fields[0] == "Z"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    bind = sub.add_parser("bind")
    bind.add_argument("output", type=Path)
    choice = bind.add_mutually_exclusive_group(required=True)
    choice.add_argument("--pid", type=int)
    choice.add_argument("--config")
    bind.add_argument("--socket")
    bind.add_argument("--owner", type=int)
    terminate = sub.add_parser("stop")
    terminate.add_argument("record", type=Path)
    terminate.add_argument("--signal", choices=["INT", "TERM", "KILL"], required=True)
    terminate.add_argument("--seconds", type=float, default=30)
    starting = sub.add_parser("stop-child")
    starting.add_argument("record", type=Path)
    starting.add_argument("--pid", type=int, required=True)
    starting.add_argument("--start-ticks", required=True)
    starting.add_argument("--owner", type=int, required=True)
    starting.add_argument("--signal", choices=["INT", "TERM", "KILL"], required=True)
    starting.add_argument("--seconds", type=float, default=30)
    absent = sub.add_parser("assert-gone")
    absent.add_argument("record", type=Path)
    args = parser.parse_args()
    if args.command == "bind":
        if args.pid is not None:
            record = observe(args.pid)
        else:
            if args.socket is None or args.owner is None:
                parser.error("node binding needs --socket and --owner")
            record = find_node(args.config, args.socket, args.owner)
        with args.output.open("x") as output:
            json.dump(record, output, indent=2)
            output.write("\n")
        print(record["pid"])
    elif args.command == "stop-child":
        # The shell captured the child's start ticks with a builtin while
        # deferring cancellation. This works before socket/exec readiness.
        identity = {"pid": args.pid, "start_ticks": args.start_ticks}
        if gone(identity):
            return
        record = observe(args.pid)
        if record["start_ticks"] != args.start_ticks or record["parent"] != args.owner:
            raise RuntimeError("starting process is not the exact owned child")
        if not args.record.exists():
            with args.record.open("x") as output:
                json.dump(record, output, indent=2)
                output.write("\n")
        stop(record, args.signal, args.seconds, child_owner=args.owner)
    elif args.command == "assert-gone":
        if not gone(json.loads(args.record.read_text())):
            raise RuntimeError(f"recorded fixture process remains live: {args.record}")
    else:
        stop(json.loads(args.record.read_text()), args.signal, args.seconds)


if __name__ == "__main__":
    main()
