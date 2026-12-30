"""Offline tests for pinned IBL data, NPY decoding and HTTPS redirects."""

import hashlib
import io
from pathlib import Path
import struct
import sys
import unittest
from unittest.mock import Mock
from urllib.request import Request

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import fetch_ibl_pulses as ibl


MAGIC = b"\x93NUMPY\x01\x00"


def npy(shape=(2,), values=(1.25, 3.5), **fields):
    header = repr({"descr": "<f8", "fortran_order": False, "shape": shape, **fields})
    header = header.encode("ascii").ljust(117) + b"\n"
    return MAGIC + struct.pack("<H", len(header)) + header + struct.pack(f"<{len(values)}d", *values)


def decode(blob, **options):
    opener = Mock()
    opener.open.return_value = io.BytesIO(blob)
    opener.open.return_value.geturl = lambda: ibl.BASE + "sample.npy"
    digest = options.pop("digest", hashlib.sha256(blob).hexdigest())
    return ibl.load_array(opener, ibl.BASE + "sample.npy", digest, **options)


class TestIBL(unittest.TestCase):
    def test_both_sessions_pin_every_array(self):
        names = set()
        for day, (_, probes) in ibl.RECORDINGS.items():
            for arrays in (*probes.values(), ibl.NIDQ[day]):
                for name, digest in arrays:
                    self.assertRegex(digest, r"^[0-9a-f]{64}$")
                    names.add(name)
        self.assertEqual(len(names), 22)

    def test_modified_data_and_missing_digest_rejected(self):
        blob = npy()
        for digest in (None, hashlib.sha256(blob).hexdigest()):
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                decode(blob[:-1] + b"X", digest=digest)

    def test_vectors_and_mappings(self):
        self.assertEqual(decode(npy()), [1.25, 3.5])
        self.assertEqual(decode(npy((1, 2)), mapping=True), [1.25, 3.5])
        if sys.byteorder == "little":
            array = decode(npy(), nidq=True)
            self.assertIsInstance(array, memoryview)
            self.assertEqual(list(array), [1.25, 3.5])

    def test_probe_size_limit_distinct_from_nidq(self):
        blob = npy((65536,), (1.0,) * 65536)
        with self.assertRaisesRegex(ValueError, "Unexpected NPY"):
            decode(blob)
        if sys.byteorder == "little":
            self.assertEqual(len(decode(blob, nidq=True)), 65536)

    def test_malformed_headers(self):
        for blob in (MAGIC, MAGIC + b"\x01", MAGIC + b"\xff\xff\n",
                     MAGIC + b"\x02\x00{\n", MAGIC + b"\x03\x00[]\n",
                     npy(descr=">f8"), npy(fortran_order=True)):
            with self.subTest(blob=blob), self.assertRaises(ValueError):
                decode(blob)

    def test_reject_wrong_shape_and_length_even_with_correct_hash(self):
        for blob in (npy((1234,), (1.0,)), npy((1,)), npy()[:-1], npy() + b"X",
                     npy((1, 2)), npy((True,), (1.0,)), npy((0,), ()), npy([2])):
            with self.subTest(blob=blob), self.assertRaisesRegex(ValueError, "shape"):
                decode(blob)
        for shape in ((2,), (2, 1)):
            with self.assertRaisesRegex(ValueError, "shape"):
                decode(npy(shape), mapping=True)

    def test_reject_downgrade_or_origin_change_before_following(self):
        redirect = ibl.IBLRedirect()
        request = Request(ibl.BASE)
        for url in (f"http://{ibl.HOST}/", f"https://{ibl.HOST}:8443/",
                    f"https://{ibl.HOST}.example.org/", f"https://{ibl.HOST}@example.org/"):
            with self.subTest(url=url), self.assertRaisesRegex(ValueError, "same-origin"):
                redirect.redirect_request(request, None, 302, "", {}, url)
        for url in (ibl.BASE, f"https://{ibl.HOST}:443/next"):
            result = redirect.redirect_request(request, None, 302, "", {}, url)
            self.assertEqual(result.full_url, url)


if __name__ == "__main__":
    unittest.main()
