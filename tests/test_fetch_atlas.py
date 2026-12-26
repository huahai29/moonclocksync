"""Offline tests of the fixed RIPE Atlas download and privacy boundary."""

from contextlib import redirect_stderr
from decimal import Decimal
import hashlib
import io
from ipaddress import IPv4Address
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch
from urllib.request import Request

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import fetch_atlas_timing as atlas


def sample(**changes):
    return {
        "type": "ntp", "af": 4, "proto": "UDP", "msm_id": atlas.MEASUREMENT,
        "timestamp": atlas.START, "prb_id": 888001,
        "dst_addr": str(IPv4Address(10)), "src_addr": str(IPv4Address(11)),
        "mode": "server", "stratum": 2, "li": "no",
        "result": [{"origin-ts": 3939408000, "receive-ts": 3939408000,
                    "transmit-ts": 3939408000, "final-ts": 3939408000,
                    "ref-id": "private"}],
        **changes,
    }


def payload(*records):
    return json.dumps(records).encode("ascii")


def opener(blob, url=atlas.URL):
    response = io.BytesIO(blob)
    response.geturl = lambda: url
    transport = Mock()
    transport.open.return_value = response
    return transport


class TestAtlas(unittest.TestCase):
    def test_source_precision_before_binary64(self):
        stamp = Decimal("3939408000.0000001")
        self.assertEqual(float(stamp) - float(atlas.ORIGIN), 0.0)
        self.assertEqual(atlas.relative_seconds(stamp), 1e-7)
        blob = payload(sample()).replace(b"3939408000", str(stamp).encode())
        self.assertEqual(json.loads(atlas.normalize(blob))[0]["packets"][0]["sent"], 1e-7)
        for invalid in (True, 0.1, "1", -1, 2**32, Decimal("Infinity"), Decimal("1e-25")):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                atlas.relative_seconds(invalid)

    def test_distinct_servers_stable_order_and_allowlisted_fields(self):
        a = sample()
        b = sample(dst_addr=str(IPv4Address(1)), timestamp=atlas.START + 15)
        c = sample(prb_id=555001, result=[{"x": "*"}])
        raw = atlas.normalize(payload(a, b, c))
        self.assertEqual(raw, atlas.normalize(payload(c, b, a)))
        for value in (a["dst_addr"], a["src_addr"], b["dst_addr"], "private", "888001", "555001"):
            self.assertNotIn(value.encode(), raw)
        rows = json.loads(raw)
        self.assertEqual([(r["server"], r["probe"], r["second"]) for r in rows],
                         [(1, 2, 15), (2, 1, 0), (2, 2, 0)])
        self.assertTrue(rows[1]["packets"][0]["timeout"])
        self.assertEqual(rows[2]["packets"][0]["stratum"], 2)

    def test_packet_overrides_survive_and_missing_timestamp_remains_missing(self):
        row = sample(result=[{"stratum": 16, "li": "alarm", "mode": "client"}])
        p = json.loads(atlas.normalize(payload(row)))[0]["packets"][0]
        self.assertEqual((p["li"], p["mode"], p["stratum"]), ("unknown", "other", 16))
        self.assertIsNone(p["sent"])
        self.assertIsNone(p["arrival"])

    def test_wrong_rows_duplicate_keys_nonfinite_and_limits_rejected(self):
        for blob in (b"", b"[]", b"[NaN]", b"[Infinity]", b'[{"a":0,"a":1}]',
                     payload(sample(), sample()), b" " * (atlas.LIMIT + 1)):
            with self.assertRaises(ValueError):
                atlas.normalize(blob)
        for field, value in (("type", "other"), ("af", 6), ("msm_id", 0), ("proto", "TCP"),
                             ("prb_id", True), ("timestamp", atlas.STOP), ("dst_addr", "bad"),
                             ("timestamp", atlas.START - 1), ("stratum", None), ("mode", []),
                             ("result", []), ("result", [False]), ("result", [{"x": "bad"}]),
                             ("result", [{"origin-ts": "string"}]), ("result", [{}] * 33)):
            with self.subTest(field=field), self.assertRaises(ValueError):
                atlas.normalize(payload(sample(**{field: value})))

    def test_redirect_cannot_leave_pinned_https_resource(self):
        redirect = atlas.AtlasRedirect()
        url = atlas.URL
        atlas.check_url(url)
        for other in (url.replace("https:", "http:"), url.replace(atlas.HOST, "elsewhere.test"),
                      url.replace(atlas.HOST, "x@" + atlas.HOST),
                      url.replace(atlas.HOST, atlas.HOST + ":8080"),
                      url.replace("results/", "other/"), url + "&x=1", url + "#x",
                      url.replace(str(atlas.START), "0")):
            with self.subTest(other=other), self.assertRaises(ValueError):
                redirect.redirect_request(Request(url), None, 302, "", {}, other)

    def test_only_verified_fixture_can_create_a_new_directory(self):
        blob = payload(sample())
        expected = atlas.normalize(blob)
        with TemporaryDirectory() as parent:
            out = Path(parent) / "data"
            for source in (opener(blob), opener(blob, "https://elsewhere.test/"),
                           opener(b" " * (atlas.LIMIT + 1))):
                with self.assertRaises(ValueError):
                    atlas.prepare(source, out)
                self.assertFalse(out.exists())
            source = opener(blob)
            with patch.object(atlas, "SHA256", hashlib.sha256(expected).hexdigest()):
                atlas.prepare(source, out)
            self.assertEqual((out / "timing.json").read_bytes(), expected)
            with self.assertRaises(ValueError):
                atlas.prepare(source, out)
            source.open.assert_called_once_with(atlas.URL, timeout=30)

    def test_cli_error_does_not_echo_raw_input_or_transport_errors(self):
        stderr = io.StringIO()
        with patch.object(sys, "argv", ["fetch", "unused"]), redirect_stderr(stderr), \
                patch.object(atlas, "prepare", side_effect=ValueError("private")), \
                self.assertRaises(SystemExit) as error:
            atlas.main()
        self.assertEqual(error.exception.code, 2)
        self.assertNotIn("private", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
