"""Prepare the public IBL acceptance fixture without numeric dependencies."""

import argparse
import ast
from bisect import bisect_right
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
import time
import math
import sys
from pathlib import Path
from struct import iter_unpack
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener


HOST = "ibl.flatironinstitute.org"
BASE = f"https://{HOST}/public/mainenlab/Subjects/ZM_2240/"
SOURCES = {
    "probe00": (
        ("_spikeglx_sync.channels.probe00.c709f542-27a8-4fe8-9b0d-af7c24b4e241.npy",
         "69b8b24afed480f9bea9da2b86942ece4de946e64dcb086f27328ebf9b1773ec"),
        ("_spikeglx_sync.polarities.probe00.c8f15ccb-c484-459c-b0ae-700e667217c0.npy",
         "33cd88a20989d03967c562f9733378b59098139193b7777efd83246edb958cd5"),
        ("_spikeglx_sync.times.probe00.5aad0e38-4df3-4827-92c4-7aa4b5125fb5.npy",
         "18529c86f75ce68cf53135112f5797ed0603f0f4ee09b205aabc6b8e0dd158f3"),
        ("_spikeglx_ephysData_g0_t0.imec0.sync.0e1d8426-3266-481b-a1de-0eef7b8cd0d4.npy",
         "974a5f78d82465fb21c76ece89de89f652225d5ecff830cdaee23fe1301c1d6f"),
    ),
    "probe01": (
        ("_spikeglx_sync.channels.probe01.4d11df45-98d1-438c-8fff-c91e2cc2a24d.npy",
         "5e495b09bb0fc18ad526139efb43a3bf70956040b27d0281ec89b35332ae12ed"),
        ("_spikeglx_sync.polarities.probe01.af83aa73-993d-4338-819f-4ee8a6c01fad.npy",
         "a4e8e81d3c26d19cf3de401b6fec3d2e59080a8860911d1b82b9d4e29ac43802"),
        ("_spikeglx_sync.times.probe01.1332a766-bc36-4cd9-9df3-7cbd348c2b32.npy",
         "76ad0ee29f6d34ef60786ade5fe2aeab3b3ece9a9ea19c7c1bfe6449dfa5da6f"),
        ("_spikeglx_ephysData_g0_t0.imec1.sync.e79ecd08-e560-4ac6-9eb9-1651003169ec.npy",
         "483e5da5c57a8f87f52b0019757659f6d9ba9490af7d9f124d5fa27d67b49f04"),
    ),
}


SECOND_SOURCES = {
    "probe00": (
        ("_spikeglx_sync.channels.probe00.d8731867-293e-4b18-a996-fe52d23543b2.npy",
         "22f98e6df83d50ac84d5cccff596a8931c3f030c7dbe34270b5353bbc6a2ade7"),
        ("_spikeglx_sync.polarities.probe00.5d3f5477-a25d-402e-a3d2-616a48830207.npy",
         "0e2bacfedf2494ca06a20ff9d4926a3f86e03afea33b2584dd83019e42714c9b"),
        ("_spikeglx_sync.times.probe00.a0d2dc58-5e31-4141-a123-08a7318047f6.npy",
         "794d785a05db4adda521215706711c45e43fab0e9e6600ebf94be704a1085e75"),
        ("_spikeglx_ephysData_g0_t0.imec0.sync.68c95b4e-5c91-4b2a-8bc0-bd9d317e7f94.npy",
         "422b0d9afb9c4a236e848967358fecef448b0a8af2554bbe437e1ccdb5c6b68c"),
    ),
    "probe01": (
        ("_spikeglx_sync.channels.probe01.f6ae8e87-0706-452a-b80d-8c53ca5be920.npy",
         "22f98e6df83d50ac84d5cccff596a8931c3f030c7dbe34270b5353bbc6a2ade7"),
        ("_spikeglx_sync.polarities.probe01.473a33e2-69f7-4330-b771-50104b38d878.npy",
         "0e2bacfedf2494ca06a20ff9d4926a3f86e03afea33b2584dd83019e42714c9b"),
        ("_spikeglx_sync.times.probe01.ea14f600-b0e3-408c-85df-3d40aeefa113.npy",
         "6b926b63f92c3afd6af8af0bc7ae244e221270b1e3ec91fb537c844ac40114f6"),
        ("_spikeglx_ephysData_g0_t0.imec1.sync.0d2ffc9b-bc9a-4dd2-8c8d-2f5479288edb.npy",
         "3c3092f3721e9aa90961dc85fc34dda7b31cb20714f05332d825bab43d290ef4"),
    ),
}

RECORDINGS = {
    "2020-01-21": (4774, SOURCES),
    "2020-01-22": (4648, SECOND_SOURCES),
}


NIDQ = {
    '2020-01-21': [
        [
            '_spikeglx_sync.channels.2a73982e-34c2-4f3f-a05d-ce1c8af1b8fb.npy',
            '4b1745cbe7d3b6f3b2f58d4e33d1cb8232aab1cc8d277734e97a04186ce6d6da'
        ],
        [
            '_spikeglx_sync.polarities.7c91a603-ed35-4fc0-844d-4100c01ed292.npy',
            'd6ad96613b6af57f89ae1b3cfaae9458153afe34adc5451db44b8179a2013ec9'
        ],
        [
            '_spikeglx_sync.times.2ff67f5e-9d1e-4b17-b57a-51d96591fc89.npy',
            '13b8a48701ea855c97e793e7d933c20f6bc57520d72ae4db5e46785e4c3fdc13'
        ]
    ],
    '2020-01-22': [
        [
            '_spikeglx_sync.channels.1f030361-41b8-4fb2-8281-dbb84070604c.npy',
            'd1fcbf189e5b507e12e9394fe178c590b0f8c4e5ebe8ca3baf7c6f22be2d6793'
        ],
        [
            '_spikeglx_sync.polarities.fe28ac91-8776-49ef-8055-ac9ed1aba85c.npy',
            'ab33f26ac4edc0ed80e91d64fa8f10c31b3a5d3193e70a0c4a685ead4e3e4ad8'
        ],
        [
            '_spikeglx_sync.times.5d78bdf2-710c-4595-abc4-fc9866dba10e.npy',
            '688255d592f3e3d47bd60711656ea7c6a8d4d782515deab223040cba38e24a66'
        ]
    ]
}


def check_origin(url):
    parts = urlsplit(url)
    if parts.scheme != "https" or parts.netloc.lower() not in (HOST, HOST + ":443"):
        raise ValueError("Expected a same-origin HTTPS URL for IBL data")


class IBLRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        check_origin(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def limited_read(response, limit):
    deadline = time.monotonic() + 90
    data = bytearray()
    while len(data) <= limit:
        chunk = response.read1(min(65536, limit + 1 - len(data)))
        if time.monotonic() > deadline:
            raise TimeoutError("Fixture download exceeded the time budget")
        if not chunk:
            break
        data.extend(chunk)
    return bytes(data)


def load_array(opener, url, digest, *, mapping=False, nidq=False):
    check_origin(url)
    limit = 24 * 1024 * 1024 if nidq else 512 * 1024
    with opener.open(url, timeout=30) as response:
        check_origin(response.geturl())
        blob = limited_read(response, limit)
    if not 10 <= len(blob) <= limit or blob[:8] != b"\x93NUMPY\x01\x00":
        raise ValueError(f"Unexpected NPY file: {url}")
    if hashlib.sha256(blob).hexdigest() != digest:
        raise ValueError(f"Unexpected SHA-256 for {url}")

    end = 10 + int.from_bytes(blob[8:10], "little")
    if end > len(blob) or blob[end - 1] != 10:
        raise ValueError(f"Invalid NPY header length: {url}")
    try:
        metadata = ast.literal_eval(blob[10:end].decode("ascii"))
    except (SyntaxError, ValueError, TypeError) as exc:
        raise ValueError(f"Invalid NPY header: {url}") from exc
    # These fixtures contain only C-order float64 vectors and two-column mappings.
    if (not isinstance(metadata, dict) or metadata.keys() != {"descr", "fortran_order", "shape"}
            or metadata["descr"] != "<f8" or metadata["fortran_order"] is not False):
        raise ValueError(f"Unsupported NPY layout: {url}")
    shape = metadata["shape"]
    if (not isinstance(shape, tuple) or len(shape) != (2 if mapping else 1)
            or any(type(n) is not int or n <= 0 for n in shape)
            or (mapping and shape[1] != 2) or math.prod(shape) * 8 != len(blob) - end):
        raise ValueError(f"Invalid NPY shape or payload size: {url}")

    payload = memoryview(blob)[end:]
    if nidq:
        if sys.byteorder != "little":
            raise ValueError("NIDQ import requires little-endian float64")
        return payload.cast("d")
    return [value for value, in iter_unpack("<d", payload)]


def read_probe(opener, probe, recording):
    count, sources = RECORDINGS[recording]
    folder = BASE + recording + "/001/raw_ephys_data/"
    channels, polarities, times, mapping = (
        load_array(opener, folder + probe + "/" + name, sha, mapping=(index == 3))
        for index, (name, sha) in enumerate(sources[probe])
    )
    pulses = [
        time
        for channel, sign, time in zip(channels, polarities, times, strict=True)
        if channel == 6 and sign == 1
    ]
    if len(pulses) != count or any(
        not 0.98 < later - earlier < 1.02
        for earlier, later in zip(pulses, pulses[1:])
    ):
        raise ValueError(f"{probe}: unexpected sync pulse sequence")

    local = mapping[::2]
    session = mapping[1::2]
    if (len(local) < 2 or len(session) != len(local) or not all(map(math.isfinite, mapping))
            or any(x >= y for series in (local, session) for x, y in zip(series, series[1:]))):
        raise ValueError(f"{probe}: malformed time mapping")
    mapped = []
    for time in pulses:
        index = max(0, min(len(local) - 2, bisect_right(local, time) - 1))
        fraction = (time - local[index]) / (local[index + 1] - local[index])
        mapped.append(session[index] + fraction * (session[index + 1] - session[index]))
    if not all(map(math.isfinite, mapped)):
        raise ValueError(f"{probe}: nonfinite mapped timestamps")
    return pulses, mapped


def read_nidq(opener, recording):
    # ibllib 3B default imec_sync: channel 3 on NIDQ, 6 on each probe.
    folder = BASE + recording + "/001/raw_ephys_data/"
    channels, polarities, times = (
        load_array(opener, folder + name, sha, nidq=True) for name, sha in NIDQ[recording]
    )
    pulses = [t for c, sign, t in zip(channels, polarities, times, strict=True)
              if c == 3 and sign == 1]
    if len(pulses) != RECORDINGS[recording][0]:
        raise ValueError("Unexpected NIDQ edge count")
    return pulses


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new directory for the CSV files")
    parser.add_argument("--nidq", action="store_true", help="also fetch the raw NI sync edges")
    parser.add_argument("--direct", action="store_true", help="connect without a proxy")
    parser.add_argument("--session", choices=sorted(RECORDINGS), default="2020-01-21",
                        help="IBL ZM_2240 session date")
    args = parser.parse_args()
    _, sources = RECORDINGS[args.session]
    if args.output.exists():
        parser.error(f"output directory already exists: {args.output}")
    opener = build_opener(IBLRedirect(), ProxyHandler({}) if args.direct else ProxyHandler())
    with ThreadPoolExecutor(max_workers=2) as executor:
        first, second = executor.map(lambda probe: read_probe(opener, probe, args.session), sources)
    delta = max(abs(a - b) for a, b in zip(first[1], second[1], strict=True))
    if delta >= 0.001:
        raise ValueError(f"Published time mappings disagree by {delta * 1000:.6f} ms")

    recordings = {"probe00": first[0], "probe01": second[0]}
    if args.nidq:
        recordings["nidq"] = read_nidq(opener, args.session)
    args.output.mkdir()
    for probe, times in recordings.items():
        with (args.output / f"{probe}.csv").open("x", newline="", encoding="ascii") as handle:
            writer = csv.writer(handle, lineterminator="\n")
            writer.writerow(("pulse_id", "device_time_s"))
            writer.writerows(enumerate(times, 1))
    print(f"Exported {len(first[0])} paired pulses; mapping delta at most {delta * 1000:.6f} ms")


if __name__ == "__main__":
    main()
