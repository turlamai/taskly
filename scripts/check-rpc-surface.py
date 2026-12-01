#!/usr/bin/env python3
"""Gate the glaze route surface against rivet-schema.json (#141).

rivet-schema.json is the single source of the RPC contract. The glaze
adapter must expose every RPC 1:1 — same names, same argument order,
camelCase DTO keys, matching scalar/optional types — and nothing else.
Structured DTOs (records/lists) ride the transport's Value boundary;
their shapes are enforced by backend/business-api.rkt from the same file.

Also verifies the generated web client (packages/core/src/rpc.ts) is
up to date with the schema. Run after any schema/route/client change:

    python scripts/check-rpc-surface.py
"""
import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def camel(name: str) -> str:
    parts = name.split("-")
    return parts[0] + "".join(p[:1].upper() + p[1:] for p in parts[1:])


def type_ok(rivet_t: dict, glaze_t: dict, where: str, errors: list) -> None:
    """rivet type vs glaze transport type at the boundary."""
    rk = rivet_t["kind"]
    expected_kind = "reference" if rk == "record" else rk
    if glaze_t.get("kind") != expected_kind:
        errors.append(f"{where}: expected {expected_kind}, got {glaze_t}")
        return
    if rk in ("optional", "list"):
        type_ok(rivet_t["element"], glaze_t["element"], where + ".element", errors)
    else:
        expected = {"Void": "Null", "Any": "Value"}.get(rivet_t["name"], rivet_t["name"])
        if glaze_t.get("name") != expected:
            errors.append(f"{where}: expected {expected}, got {glaze_t}")


def main() -> int:
    rivet = json.loads((ROOT / "rivet-schema.json").read_text(encoding="utf-8"))
    glaze = json.loads((ROOT / "glaze-schema.json").read_text(encoding="utf-8"))
    errors: list[str] = []

    rpc_names = {r["name"] for r in rivet["rpcs"]}
    route_paths = {
        r["path"].lstrip("/")
        for r in glaze["routes"]
        if r["method"] == "POST" and r["path"].startswith("/api/rpc/")
    }
    expected_paths = {f"api/rpc/{n}" for n in rpc_names}
    for missing in sorted(expected_paths - route_paths):
        errors.append(f"missing glaze route: {missing}")
    for extra in sorted(route_paths - expected_paths):
        errors.append(f"glaze route not in rivet-schema.json: {extra}")

    commands = {c["name"]: c for c in glaze["schema"]["commands"]}
    for rpc in rivet["rpcs"]:
        name = rpc["name"]
        # binding name: api/rpc/<name> -> rpc<Name> (first segment camel-joined)
        binding = "rpc" + name[:1].upper() + name[1:]
        cmd = commands.get(binding)
        if cmd is None:
            errors.append(f"{name}: no glaze command binding {binding}")
            continue
        params = cmd["parameters"]
        args = rpc["arguments"]
        if len(params) != len(args):
            errors.append(f"{name}: arity {len(params)} != schema {len(args)}")
            continue
        for a, p in zip(args, params):
            want = camel(a["name"])
            if p["name"] != want:
                errors.append(f"{name}: parameter {p['name']} != {want}")
            type_ok(a["type"], p["type"], f"{name}.{want}", errors)
        type_ok(rpc["result"], cmd["result"], f"{name} result", errors)

    records = {r["name"]: r for r in glaze["schema"]["records"]}
    for record in rivet["records"]:
        actual = records.get(record["name"])
        if actual is None:
            errors.append(f"missing Glaze record: {record['name']}")
            continue
        if len(actual["fields"]) != len(record["fields"]):
            errors.append(f"{record['name']}: field count mismatch")
            continue
        for a, b in zip(record["fields"], actual["fields"]):
            if camel(a["name"]) != b["name"]:
                errors.append(f"{record['name']}: field name mismatch")
            type_ok(a["type"], b["type"], record["name"] + "." + a["name"], errors)

    # Generated client must match the schema: capture the committed file,
    # regenerate once, compare. A difference means the client was stale.
    client_path = ROOT / "packages" / "core" / "src" / "rpc.ts"
    before = client_path.read_text(encoding="utf-8")
    probe = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "gen-rpc-types.py")],
        capture_output=True, text=True,
    )
    if probe.returncode != 0:
        errors.append(f"gen-rpc-types.py failed: {probe.stderr.strip()[:200]}")
    else:
        after = client_path.read_text(encoding="utf-8")
        if before != after:
            errors.append("packages/core/src/rpc.ts was stale — regenerated; review and commit")

    if errors:
        print("RPC SURFACE GATE FAILED:")
        for e in errors:
            print(" -", e)
        return 1
    print(f"RPC surface gate PASS: {len(rpc_names)} RPCs aligned "
          f"(routes + typed commands + generated client)")
    return 0


if __name__ == "__main__":
    sys.exit(main())