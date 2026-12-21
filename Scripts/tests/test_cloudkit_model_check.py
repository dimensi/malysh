"""Offline Core Data model / CKDB checks: never call CloudKit from tests."""
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("cloudkit_schema", Path(__file__).parents[1] / "cloudkit_schema.py")
schema = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(schema)

MODEL = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<model type="com.apple.IDECoreDataModeler.DataModel" documentVersion="1.0" userDefinedModelVersionIdentifier="1">
    <entity name="BabyRecord" representedClassName="NSManagedObject" syncable="YES">
        <attribute name="id" optional="YES" indexed="YES" attributeType="UUID" usesScalarValueType="NO"/>
        <attribute name="name" optional="YES" attributeType="String"/>
        <relationship name="events" optional="YES" toMany="YES" deletionRule="Cascade" destinationEntity="EventRecord" inverseName="baby" inverseEntity="EventRecord"/>
    </entity>
    <entity name="EventRecord" representedClassName="NSManagedObject" syncable="YES">
        <attribute name="kind" optional="YES" indexed="YES" attributeType="String"/>
        <attribute name="start" optional="YES" indexed="YES" attributeType="Date" usesScalarValueType="NO"/>
        <attribute name="modifiedAt" optional="YES" attributeType="Date" usesScalarValueType="NO"/>
        <attribute name="flag" optional="YES" attributeType="Boolean" usesScalarValueType="YES"/>
        <relationship name="baby" optional="YES" maxCount="1" deletionRule="Nullify" destinationEntity="BabyRecord" inverseName="events" inverseEntity="BabyRecord"/>
    </entity>
</model>'''

SNAPSHOT = '''DEFINE SCHEMA
    RECORD TYPE CD_BabyRecord (
        CD_entityName STRING QUERYABLE SEARCHABLE SORTABLE,
        CD_id STRING QUERYABLE SEARCHABLE SORTABLE,
        CD_moveReceipt BYTES QUERYABLE SORTABLE,
        CD_moveReceipt_ckAsset ASSET,
        CD_name STRING QUERYABLE SEARCHABLE SORTABLE,
        CD_payload_ckAsset ASSET,
        "___etag" STRING,
        GRANT READ TO "_world"
    );
    RECORD TYPE CD_EventRecord (
        CD_baby STRING QUERYABLE SEARCHABLE SORTABLE,
        CD_flag INT64 QUERYABLE SORTABLE,
        CD_kind STRING QUERYABLE SEARCHABLE SORTABLE,
        CD_modifiedAt TIMESTAMP QUERYABLE SORTABLE,
        CD_start TIMESTAMP QUERYABLE SORTABLE,
        "___recordID" REFERENCE,
        GRANT READ TO "_world"
    );
    RECORD TYPE Users (
        "___etag" STRING,
        roles LIST<INT64>,
        GRANT READ TO "_world"
    );
    RECORD TYPE "cloudkit.share" (
        "cloudkit.title" STRING,
        GRANT READ TO "_world"
    );'''


def without_record(text, record):
    start = text.index("    RECORD TYPE " + record)
    end = text.index("    RECORD TYPE ", start + 1)
    return text[:start] + text[end:]


class ModelCheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.model = self.root / "Model.xcdatamodeld"
        self.version = self.model / "V1.xcdatamodel"
        self.version.mkdir(parents=True)
        (self.version / "contents").write_text(MODEL)
        with (self.model / ".xccurrentversion").open("wb") as stream:
            plistlib.dump({"_XCCurrentVersionName": "V1.xcdatamodel"}, stream)
        self.snapshot = self.root / "CloudKit/development.ckdb"
        self.snapshot.parent.mkdir(parents=True)
        self.snapshot.write_text(SNAPSHOT)
        self.report = self.root / "Artifacts/CloudKit/report.json"
        for name, value in [("MODEL", self.model), ("SCHEMA", self.snapshot), ("REPORT", self.report)]:
            patcher = patch.object(schema, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        patcher = patch.object(schema, "cktool")
        self.cktool = patcher.start()
        self.addCleanup(patcher.stop)

    def test_matching_model_ignores_system_fields_and_allows_unindexed_options(self):
        report = schema.check_model()
        self.assertEqual(report["command"], "check-model")
        self.assertEqual(report["status"], "checked")
        self.assertTrue(report["compatible"])
        self.assertEqual(report["errors"], [])
        self.assertEqual(json.loads(self.report.read_text())["compatible"], True)
        self.cktool.assert_not_called()

    def test_mismatches_fail_with_specific_errors(self):
        cases = [
            ("missing field", lambda text: text.replace("        CD_flag INT64 QUERYABLE SORTABLE,\n", ""),
             "Missing field: CD_EventRecord.CD_flag"),
            ("wrong type", lambda text: text.replace("CD_flag INT64", "CD_flag DOUBLE"),
             "Changed field type: CD_EventRecord.CD_flag"),
            ("extra field", lambda text: text.replace("        CD_name STRING",
                                                      "        CD_extra STRING QUERYABLE SORTABLE,\n        CD_name STRING"),
             "Extra field: CD_BabyRecord.CD_extra"),
            ("missing record type", lambda text: without_record(text, "CD_EventRecord"),
             "Missing record type: CD_EventRecord"),
            ("missing index option", lambda text: text.replace(
                "CD_kind STRING QUERYABLE SEARCHABLE SORTABLE", "CD_kind STRING QUERYABLE SORTABLE"),
             "Missing index option: CD_EventRecord.CD_kind SEARCHABLE"),
        ]
        for name, mutate, expected in cases:
            with self.subTest(name=name):
                self.snapshot.write_text(mutate(SNAPSHOT))
                with self.assertRaisesRegex(schema.SchemaError, re.escape(expected)):
                    schema.check_model()
                report = json.loads(self.report.read_text())
                self.assertEqual(report["command"], "check-model")
                self.assertFalse(report["compatible"])
                self.assertIn(expected, "\n".join(report["errors"]))
        self.cktool.assert_not_called()

    def test_shared_sleep_all_or_none_bytes_only_no_public_grants(self):
        fragments = [
            f'RECORD TYPE {name} (payload BYTES);' for name in sorted(schema.SHARED_SLEEP_RECORD_TYPES)
        ]
        cases = [
            ("legacy", [], None),
            ("complete", fragments, None),
            ("partial", fragments[:-1], "Missing Shared Sleep record type:"),
            ("wrong type", [*fragments[:-1], fragments[-1].replace("BYTES", "STRING")],
             "Invalid Shared Sleep fields:"),
            ("extra field", [*fragments[:-1], fragments[-1].replace("BYTES", "BYTES, metadata STRING")],
             "Invalid Shared Sleep fields:"),
            ("index", [*fragments[:-1], fragments[-1].replace("BYTES", "BYTES SORTABLE")],
             "Invalid Shared Sleep fields:"),
            ("public grant", [*fragments[:-1], fragments[-1].replace("BYTES", 'BYTES, GRANT READ TO "_world"')],
             "Public grants are forbidden for Shared Sleep:"),
            ("not reserved", [*fragments, 'RECORD TYPE SleepUnexpectedV1 (payload BYTES);'],
             "Extra record type: SleepUnexpectedV1"),
        ]
        for name, extra, error in cases:
            with self.subTest(name=name):
                self.snapshot.write_text(SNAPSHOT + "\n" + "\n".join(extra))
                if error:
                    with self.assertRaisesRegex(schema.SchemaError, error):
                        schema.check_model()
                else:
                    self.assertTrue(schema.check_model()["compatible"])
        self.cktool.assert_not_called()

    def test_unknown_attribute_type_fails_closed(self):
        (self.version / "contents").write_text(MODEL.replace('attributeType="Boolean"', 'attributeType="Transformable"'))
        with self.assertRaisesRegex(schema.SchemaError, "Unknown Core Data attribute type: CD_EventRecord.CD_flag"):
            schema.check_model()
        report = json.loads(self.report.read_text())
        self.assertEqual(report["status"], "incomplete")
        self.assertIsNone(report["compatible"])
        self.cktool.assert_not_called()


class RepositoryModelTests(unittest.TestCase):
    @unittest.skipIf(os.environ.get("MALYSH_CLOUDKIT_ALLOW_STALE_SNAPSHOT") == "1",
                     "manual workflow_dispatch prepare may use a snapshot older than the Core Data model")
    def test_versioned_v6_model_matches_snapshot(self):
        with tempfile.TemporaryDirectory() as temporary:
            report = Path(temporary) / "report.json"
            with patch.object(schema, "REPORT", report):
                result = schema.check_model()
        self.assertTrue(result["compatible"])
        self.assertEqual(result["errors"], [])


class LiveCheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.model = self.root / "Model.xcdatamodeld"
        self.version = self.model / "V1.xcdatamodel"
        self.version.mkdir(parents=True)
        (self.version / "contents").write_text(MODEL)
        with (self.model / ".xccurrentversion").open("wb") as stream:
            plistlib.dump({"_XCCurrentVersionName": "V1.xcdatamodel"}, stream)
        self.snapshot = self.root / "CloudKit/development.ckdb"
        self.snapshot.parent.mkdir(parents=True)
        self.snapshot.write_text(SNAPSHOT)
        self.report = self.root / "Artifacts/CloudKit/report.json"
        for name, value in [("MODEL", self.model), ("SCHEMA", self.snapshot), ("REPORT", self.report)]:
            patcher = patch.object(schema, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.calls = []
        self.exports = {"development": SNAPSHOT}
        patcher = patch.object(schema, "cktool", side_effect=self.fake_cktool)
        patcher.start()
        self.addCleanup(patcher.stop)

    def fake_cktool(self, command, environment, *arguments):
        self.calls.append((command, environment, arguments))
        if command == "export-schema" and environment in self.exports:
            Path(arguments[1]).write_text(self.exports[environment])

    def test_check_development_matches_versioned_snapshot_without_import(self):
        report = schema.run("check-development")
        self.assertTrue(report["compatible"])
        self.assertEqual([(call[0], call[1]) for call in self.calls], [("export-schema", "development")])
        self.assertFalse(any(call[0] == "import-schema" for call in self.calls))

    def test_check_development_detects_drift_without_import(self):
        self.exports["development"] = SNAPSHOT.replace("CD_kind STRING", "CD_kind INT64")
        with self.assertRaisesRegex(schema.SchemaError, "Development differs from versioned schema"):
            schema.run("check-development")
        self.assertEqual([(call[0], call[1]) for call in self.calls], [("export-schema", "development")])
        report = json.loads(self.report.read_text())
        self.assertEqual(report["command"], "check-development")
        self.assertFalse(report["compatible"])

    def test_import_development_aborts_before_cktool_when_model_differs(self):
        self.snapshot.write_text(SNAPSHOT.replace("CD_flag INT64", "CD_flag DOUBLE"))
        with self.assertRaises(schema.SchemaError):
            schema.run("import-development", confirm=True)
        self.assertEqual(self.calls, [])


if __name__ == "__main__":
    unittest.main()
