#!/usr/bin/env python3
"""Prepare and inspect CloudKit schema; production is always read-only."""

import argparse
import difflib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ElementTree

ROOT = Path(__file__).resolve().parents[1]
TEAM = "YBBAN7R28K"
CONTAINER = "iCloud.dev.dimensi.malysh"
SCHEMA = ROOT / "CloudKit/development.ckdb"
MODEL = ROOT / "Resources/Malysh.xcdatamodeld"
REPORT = ROOT / "Artifacts/CloudKit/report.json"


class SchemaError(Exception):
    pass


# Tokenize comments before identifiers, preserving comment markers inside quotes.
TOKEN = re.compile(r'\s+|//[^\n]*|--[^\n]*|/\*[\s\S]*?\*/|"(?:[^"\\]|\\.)*"|[A-Za-z_][A-Za-z_0-9.]*|[(),;<>]')
PRIMITIVES = {"ASSET", "BYTES", "DOUBLE", "INT64", "LOCATION", "REFERENCE", "STRING", "TIMESTAMP"}
INDEXES = {"QUERYABLE", "SORTABLE", "SEARCHABLE"}
IMPLICIT = {"___createTime": "TIMESTAMP", "___createdBy": "REFERENCE", "___etag": "STRING",
            "___modTime": "TIMESTAMP", "___modifiedBy": "REFERENCE", "___recordID": "REFERENCE"}
ATTRIBUTE_TYPES = {"String": "STRING", "UUID": "STRING", "Date": "TIMESTAMP", "Binary": "BYTES",
                   "Boolean": "INT64", "Integer 16": "INT64", "Integer 32": "INT64",
                   "Integer 64": "INT64", "Double": "DOUBLE", "Float": "DOUBLE", "Decimal": "DOUBLE"}
IGNORED_FIELDS = {"CD_entityName", "CD_moveReceipt", "CD_moveReceipt_ckAsset"}
IGNORED_RECORD_TYPES = {"Users", "cloudkit.share"}
SHARED_SLEEP_RECORD_TYPES = {"SleepDiaryHeadV1", "SleepSessionV1", "SleepCommandReceiptV1"}


def parse_schema(source):
    tokens = []
    pos = 0
    while pos < len(source):
        match = TOKEN.match(source, pos)
        if not match:
            raise SchemaError("Unsupported CKDB syntax at offset %d" % pos)
        value = match.group()
        pos = match.end()
        if value.isspace() or value.startswith(("//", "--", "/*")):
            continue
        if value.startswith('"'):
            try:
                tokens.append((json.loads(value), True))
            except ValueError as error:
                raise SchemaError("Unsupported quoted identifier") from error
        else:
            tokens.append((value, False))
    cursor = 0

    def peek(word):
        return cursor < len(tokens) and not tokens[cursor][1] and tokens[cursor][0].upper() == word

    def take(word):
        nonlocal cursor
        if not peek(word):
            raise SchemaError("Expected %s at token %d" % (word, cursor))
        cursor += 1

    def identifier():
        nonlocal cursor
        if cursor >= len(tokens):
            raise SchemaError("Missing identifier")
        value, quoted = tokens[cursor]
        if not quoted and not re.fullmatch(r'[A-Za-z_][A-Za-z_0-9.]*', value):
            raise SchemaError("Invalid identifier")
        cursor += 1
        return value

    def field_type():
        if peek("ENCRYPTED"):
            take("ENCRYPTED")
            value = identifier().upper()
            if value not in {"BYTES", "STRING", "DOUBLE", "INT64", "LOCATION", "TIMESTAMP"}:
                raise SchemaError("Unsupported encrypted type")
            return "ENCRYPTED " + value
        if peek("LIST"):
            take("LIST")
            take("<")
            inner = field_type()
            if inner.startswith("LIST"):
                raise SchemaError("Nested LIST is unsupported")
            take(">")
            return "LIST<%s>" % inner
        if peek("NUMBER"):
            take("NUMBER")
            if not peek("PREFERRED"):
                return "NUMBER"
            take("PREFERRED")
            take("AS")
            value = identifier().upper()
            if value not in {"DOUBLE", "INT64"}:
                raise SchemaError("Unknown NUMBER preference")
            return "NUMBER PREFERRED AS " + value
        value = identifier().upper()
        if value not in PRIMITIVES:
            raise SchemaError("Unknown field type: " + value)
        return value

    take("DEFINE")
    take("SCHEMA")
    if peek(";"):
        take(";")
    result = {"roles": ["_creator", "_world", "_icloud"], "records": {}}
    while cursor < len(tokens):
        if peek("CREATE"):
            take("CREATE")
            take("ROLE")
            role = identifier()
            take(";")
            if role in result["roles"] and role not in {"_creator", "_world", "_icloud"}:
                raise SchemaError("Duplicate role")
            if role not in result["roles"]:
                result["roles"].append(role)
            continue
        take("RECORD")
        take("TYPE")
        name = identifier()
        if name in result["records"]:
            raise SchemaError("Duplicate record type")
        take("(")
        record = {"fields": {}, "grants": []}
        while not peek(")"):
            if peek("GRANT"):
                take("GRANT")
                permissions = [identifier().upper()]
                while peek(","):
                    take(",")
                    permissions.append(identifier().upper())
                if not set(permissions) <= {"READ", "WRITE", "CREATE"}:
                    raise SchemaError("Unknown grant")
                take("TO")
                role = identifier()
                record["grants"].extend((permission, role) for permission in permissions)
            else:
                field = identifier()
                if field in record["fields"]:
                    raise SchemaError("Duplicate field")
                kind = field_type()
                options = []
                while cursor < len(tokens) and tokens[cursor][0].upper() in INDEXES and not tokens[cursor][1]:
                    option = identifier().upper()
                    if option in options:
                        raise SchemaError("Duplicate field option")
                    options.append(option)
                record["fields"][field] = {"type": kind, "options": sorted(options)}
            if not peek(","):
                break
            take(",")
        take(")")
        take(";")
        record["grants"] = sorted(set(record["grants"]))
        for field, kind in IMPLICIT.items():
            record["fields"].setdefault(field, {"type": kind, "options": []})
        result["records"][name] = record
    result["roles"].sort()
    return result


def incompatible(baseline, candidate):
    errors = []
    for role in baseline["roles"]:
        if role not in candidate["roles"]:
            errors.append("Removed role: " + role)
    for name, old in baseline["records"].items():
        new = candidate["records"].get(name)
        if new is None:
            errors.append("Removed record type: " + name)
            continue
        if old["grants"] != new["grants"]:
            errors.append("Changed permissions: " + name)
        for field, definition in old["fields"].items():
            replacement = new["fields"].get(field)
            if replacement is None:
                errors.append("Removed field: " + name + "." + field)
            elif definition["type"] != replacement["type"]:
                errors.append("Changed field type/encryption: " + name + "." + field)
            elif not set(definition["options"]) <= set(replacement["options"]):
                errors.append("Removed index: " + name + "." + field)
    return sorted(errors)


def canonical(schema):
    return json.dumps(schema, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def is_ignored_field(name):
    return name in IGNORED_FIELDS or name.startswith("___") or name.endswith("_ckAsset")


def current_model_contents():
    try:
        with (MODEL / ".xccurrentversion").open("rb") as stream:
            version = plistlib.load(stream)["_XCCurrentVersionName"]
        path = MODEL / str(version) / "contents"
    except (OSError, plistlib.InvalidFileException, KeyError, TypeError) as error:
        raise SchemaError("Cannot resolve current Core Data model: " + str(error)) from error
    if not path.is_file():
        raise SchemaError("Missing Core Data model contents: " + str(path))
    return path


def parse_model(path):
    try:
        root = ElementTree.parse(path).getroot()
    except (OSError, ElementTree.ParseError) as error:
        raise SchemaError("Cannot parse Core Data model: " + str(path)) from error
    if root.tag != "model":
        raise SchemaError("Unexpected Core Data model root: " + root.tag)
    records = {}
    for entity in root.findall("entity"):
        name = entity.get("name")
        if not name:
            raise SchemaError("Core Data entity without a name")
        record_name = "CD_" + name
        if record_name in records:
            raise SchemaError("Duplicate Core Data entity: " + name)
        fields = {}
        for attribute in entity.findall("attribute"):
            field = attribute.get("name")
            if not field:
                raise SchemaError("Core Data attribute without a name: " + name)
            attribute_type = attribute.get("attributeType")
            if attribute_type not in ATTRIBUTE_TYPES:
                raise SchemaError("Unknown Core Data attribute type: %s.CD_%s (%s)" %
                                  (record_name, field, attribute_type))
            fields["CD_" + field] = {"type": ATTRIBUTE_TYPES[attribute_type],
                                     "indexed": attribute.get("indexed") == "YES"}
        for relationship in entity.findall("relationship"):
            # to-many relationships are not exported to CKDB; only to-one becomes a scalar field.
            if relationship.get("toMany") == "YES":
                continue
            field = relationship.get("name")
            if not field:
                raise SchemaError("Core Data relationship without a name: " + name)
            key = "CD_" + field
            if key in fields:
                raise SchemaError("Duplicate Core Data field: %s.%s" % (record_name, key))
            fields[key] = {"type": "STRING", "indexed": False}
        records[record_name] = fields
    return records


def filtered_schema(schema):
    # IGNORED_FIELDS and IGNORED_RECORD_TYPES are NSPersistentCloudKitContainer system
    # artifacts, not model content, so they are dropped before comparing with Core Data.
    records = {}
    for name, record in schema["records"].items():
        if name in IGNORED_RECORD_TYPES:
            continue
        records[name] = {field: definition for field, definition in record["fields"].items()
                         if not is_ignored_field(field)}
    return records


def shared_sleep_schema_errors(schema):
    """A closed set of optional V1 types: all absent is legacy, all valid enables Development tests."""
    records = schema["records"]
    present = SHARED_SLEEP_RECORD_TYPES & records.keys()
    if not present:
        return []
    errors = ["Missing Shared Sleep record type: " + name
              for name in SHARED_SLEEP_RECORD_TYPES - present]
    for name in present:
        record = records[name]
        custom = {field: definition for field, definition in record["fields"].items()
                  if field not in IMPLICIT}
        if custom != {"payload": {"type": "BYTES", "options": []}}:
            errors.append("Invalid Shared Sleep fields: " + name)
        for field, kind in IMPLICIT.items():
            if record["fields"][field]["type"] != kind:
                errors.append("Invalid Shared Sleep system field: %s.%s" % (name, field))
        # Apple applies schema GRANTs only to the public DB. These types must
        # not be usable there; private/share permissions do not need grants.
        if record["grants"]:
            errors.append("Public grants are forbidden for Shared Sleep: " + name)
    return sorted(errors)


def model_errors(model, schema):
    errors = shared_sleep_schema_errors(schema)
    records = filtered_schema(schema)
    for name in sorted(model):
        actual = records.get(name)
        if actual is None:
            errors.append("Missing record type: " + name)
            continue
        expected_fields = model[name]
        for field in sorted(expected_fields):
            definition = expected_fields[field]
            replacement = actual.get(field)
            if replacement is None:
                errors.append("Missing field: %s.%s" % (name, field))
            elif definition["type"] != replacement["type"]:
                errors.append("Changed field type: %s.%s (model %s, snapshot %s)" %
                              (name, field, definition["type"], replacement["type"]))
            elif definition["indexed"]:
                # Real CloudKit adds QUERYABLE SORTABLE to every scalar and SEARCHABLE to
                # strings, so only indexed="YES" fields are held to the index requirement.
                required = {"QUERYABLE", "SORTABLE"}
                if definition["type"] == "STRING":
                    required.add("SEARCHABLE")
                missing = required - set(replacement["options"])
                if missing:
                    errors.append("Missing index option: %s.%s %s" %
                                  (name, field, " ".join(sorted(missing))))
        for field in sorted(set(actual) - set(expected_fields)):
            errors.append("Extra field: %s.%s" % (name, field))
    for name in sorted(set(records) - set(model) - SHARED_SLEEP_RECORD_TYPES):
        errors.append("Extra record type: " + name)
    return sorted(errors)


def check_model():
    atomic_write(REPORT, json.dumps({"command": "check-model", "status": "incomplete", "compatible": None}) + "\n")
    model = parse_model(current_model_contents())
    if not SCHEMA.is_file():
        raise SchemaError("Missing versioned CloudKit snapshot: " + str(SCHEMA))
    snapshot = parse_schema(SCHEMA.read_text(encoding="utf-8"))
    errors = model_errors(model, snapshot)
    report = {"command": "check-model", "status": "checked", "compatible": not errors, "errors": errors}
    report["next_action"] = ("Update Resources/Malysh.xcdatamodeld and CloudKit/development.ckdb together; "
                             "prepare a verified Development snapshot before releasing"
                             if errors else "Core Data model matches the versioned CloudKit snapshot")
    atomic_write(REPORT, json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    if errors:
        raise SchemaError("; ".join(errors))
    return report


def check_development():
    atomic_write(REPORT, json.dumps({"command": "check-development", "status": "incomplete", "compatible": None}) + "\n")
    with tempfile.TemporaryDirectory(prefix="malysh-cloudkit-") as temporary:
        path = Path(temporary) / "development.ckdb"
        cktool("export-schema", "development", "--output-file", path)
        if not path.is_file() or not path.stat().st_size:
            raise SchemaError("Missing or empty development export")
        development = parse_schema(path.read_text(encoding="utf-8"))
    if not SCHEMA.is_file():
        raise SchemaError("No versioned schema; run prepare after configuring credentials")
    versioned = parse_schema(SCHEMA.read_text(encoding="utf-8"))
    errors = [] if development == versioned else ["Development differs from versioned schema"]
    errors.extend(shared_sleep_schema_errors(development))
    diff = list(difflib.unified_diff(canonical(versioned).splitlines(), canonical(development).splitlines(),
                                     fromfile="versioned", tofile="development", lineterm=""))
    report = {"command": "check-development", "status": "checked", "team": TEAM, "container": CONTAINER,
              "compatible": not errors, "errors": errors, "diff": diff, "dry_run": True}
    report["next_action"] = ("Development drift: export and commit a new verified snapshot, or revert the live schema change"
                             if errors else "Development matches the versioned snapshot")
    atomic_write(REPORT, json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    if errors:
        raise SchemaError("; ".join(errors))
    return report


def atomic_write(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix="." + path.name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            stream.write(content)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def cktool(command, environment, *arguments):
    # Never forward captured output: cktool errors may contain sensitive details.
    args = ["xcrun", "cktool", command, "--team-id", TEAM, "--container-id", CONTAINER,
            "--environment", environment, *map(str, arguments)]
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode:
        hint = "check management-token access and network locally" if command == "export-schema" else "inspect schema syntax and cktool diagnostics locally"
        raise SchemaError("cktool %s (%s) failed with exit %d; %s" %
                          (command, environment, result.returncode, hint))


def run(command="prepare", dry_run=False, confirm=False):
    if command == "check-model":
        return check_model()
    if command == "check-development":
        return check_development()
    dry_run = dry_run or command == "check"
    if command == "import-development" and not confirm:
        raise SchemaError("import-development requires --confirm-import-development")
    if command == "import-development":
        # Fail closed: Development may only receive a snapshot that passes check-model.
        check_model()
    atomic_write(REPORT, json.dumps({"command": command, "status": "incomplete", "compatible": None}) + "\n")
    with tempfile.TemporaryDirectory(prefix="malysh-cloudkit-") as temporary:
        paths = {env: Path(temporary) / (env + ".ckdb") for env in ("development", "production")}
        schemas = {}
        for env, path in paths.items():
            cktool("export-schema", env, "--output-file", path)
            if not path.is_file() or not path.stat().st_size:
                raise SchemaError("Missing or empty " + env + " export")
            schemas[env] = parse_schema(path.read_text(encoding="utf-8"))
        candidate_path = SCHEMA if command in {"import-development", "verify-production"} else paths["development"]
        if not candidate_path.is_file():
            raise SchemaError("No versioned schema; run prepare after configuring credentials")
        candidate_text = candidate_path.read_text(encoding="utf-8")
        candidate = parse_schema(candidate_text)
        cktool("validate-schema", "development", "--file", candidate_path)
        errors = incompatible(schemas["production"], candidate)
        errors.extend(shared_sleep_schema_errors(candidate))
        if command == "import-development":
            errors += incompatible(schemas["development"], candidate)
        diff = list(difflib.unified_diff(canonical(schemas["production"]).splitlines(),
                                        canonical(candidate).splitlines(), fromfile="production", tofile="candidate", lineterm=""))
        if command == "verify-production" and schemas["production"] != candidate:
            errors.append("Production differs from versioned schema")
        report = {"command": command, "status": "checked", "team": TEAM, "container": CONTAINER,
                  "compatible": not errors, "errors": sorted(set(errors)), "diff": diff, "dry_run": dry_run}
        report["next_action"] = ("CloudKit Console: review Development → Deploy Schema Changes → Production for " + CONTAINER
                                 if diff else "Production matches candidate; no schema deployment needed")
        atomic_write(REPORT, json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        if errors:
            raise SchemaError("; ".join(sorted(set(errors))))
        if command == "prepare" and not dry_run:
            # Retain exact real export, but avoid rewriting for formatting/order-only changes.
            if not SCHEMA.exists() or parse_schema(SCHEMA.read_text(encoding="utf-8")) != candidate:
                atomic_write(SCHEMA, candidate_text)
        if command == "import-development" and not dry_run and schemas["development"] != candidate:
            report["status"] = "import-incomplete"
            atomic_write(REPORT, json.dumps(report, ensure_ascii=False, indent=2) + "\n")
            cktool("import-schema", "development", "--validate", "--file", candidate_path)
            verified_path = Path(temporary) / "verified-development.ckdb"
            cktool("export-schema", "development", "--output-file", verified_path)
            if parse_schema(verified_path.read_text(encoding="utf-8")) != candidate:
                raise SchemaError("Development after import differs from candidate")
            report["status"] = "import-verified"
            atomic_write(REPORT, json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", nargs="?", default="prepare",
                        choices=["prepare", "check", "check-model", "check-development",
                                 "import-development", "verify-production"])
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--confirm-import-development", action="store_true")
    args = parser.parse_args()
    try:
        report = run(args.command, args.dry_run or args.command == "check", args.confirm_import_development)
        print("CloudKit schema checked. Production is read-only. Report: " + str(REPORT.relative_to(ROOT)))
        print("\n".join(report.get("diff", [])) or "No semantic schema changes.")
        print(report["next_action"])
    except (SchemaError, OSError, UnicodeError) as error:
        print("CloudKit schema: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
