"""Prepare the public IBL acceptance fixture without numeric dependencies."""

import argparse
import ast
from bisect import bisect_right
from concurrent.futures import ThreadPoolExecutor
import csv
import hashlib
import math
import sys
from pathlib import Path
from struct import iter_unpack
from urllib.request import ProxyHandler, build_opener


BASE = "https://ibl.flatironinstitute.org/public/mainenlab/Subjects/ZM_2240/"
SOURCES = {
    "probe00": (
        "_spikeglx_sync.channels.probe00.c709f542-27a8-4fe8-9b0d-af7c24b4e241.npy",
        "_spikeglx_sync.polarities.probe00.c8f15ccb-c484-459c-b0ae-700e667217c0.npy",
        "_spikeglx_sync.times.probe00.5aad0e38-4df3-4827-92c4-7aa4b5125fb5.npy",
        "_spikeglx_ephysData_g0_t0.imec0.sync.0e1d8426-3266-481b-a1de-0eef7b8cd0d4.npy",
    ),
    "probe01": (
        "_spikeglx_sync.channels.probe01.4d11df45-98d1-438c-8fff-c91e2cc2a24d.npy",
        "_spikeglx_sync.polarities.probe01.af83aa73-993d-4338-819f-4ee8a6c01fad.npy",
        "_spikeglx_sync.times.probe01.1332a766-bc36-4cd9-9df3-7cbd348c2b32.npy",
        "_spikeglx_ephysData_g0_t0.imec1.sync.e79ecd08-e560-4ac6-9eb9-1651003169ec.npy",
    ),
}


SECOND_SOURCES = {
    "probe00": (
        "_spikeglx_sync.channels.probe00.d8731867-293e-4b18-a996-fe52d23543b2.npy",
        "_spikeglx_sync.polarities.probe00.5d3f5477-a25d-402e-a3d2-616a48830207.npy",
        "_spikeglx_sync.times.probe00.a0d2dc58-5e31-4141-a123-08a7318047f6.npy",
        "_spikeglx_ephysData_g0_t0.imec0.sync.68c95b4e-5c91-4b2a-8bc0-bd9d317e7f94.npy",
    ),
    "probe01": (
        "_spikeglx_sync.channels.probe01.f6ae8e87-0706-452a-b80d-8c53ca5be920.npy",
        "_spikeglx_sync.polarities.probe01.473a33e2-69f7-4330-b771-50104b38d878.npy",
        "_spikeglx_sync.times.probe01.ea14f600-b0e3-408c-85df-3d40aeefa113.npy",
        "_spikeglx_ephysData_g0_t0.imec1.sync.0d2ffc9b-bc9a-4dd2-8c8d-2f5479288edb.npy",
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


def load_array(opener, url, digest=None):
    limit = 24 * 1024 * 1024 if digest else 512 * 1024
    with opener.open(url, timeout=30) as response:
        blob = response.read(limit + 1)
    if len(blob) > limit or blob[:8] != b"\x93NUMPY\x01\x00":
        raise ValueError(f"Unexpected NPY file: {url}")
    if digest and hashlib.sha256(blob).hexdigest() != digest:
        raise ValueError(f"Unexpected SHA-256 for {url}")
    end = 10 + int.from_bytes(blob[8:10], "little")
    metadata = ast.literal_eval(blob[10:end].decode("ascii"))
    formats = {"<f8": "<d", "<i8": "<q", "<u8": "<Q"}
    if metadata["fortran_order"] or metadata["descr"] not in formats:
        raise ValueError(f"Unsupported NPY layout: {url}")
    if digest:
        if metadata["descr"] != "<f8" or sys.byteorder != "little":
            raise ValueError("NIDQ import requires little-endian float64")
        return memoryview(blob)[end:].cast("d")
    return [value for value, in iter_unpack(formats[metadata["descr"]], blob[end:])]


def read_probe(opener, probe, recording):
    count, sources = RECORDINGS[recording]
    folder = BASE + recording + "/001/raw_ephys_data/"
    channels, polarities, times, mapping = (
        load_array(opener, folder + probe + "/" + name) for name in sources[probe]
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
        load_array(opener, folder + name, sha) for name, sha in NIDQ[recording]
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
    opener = build_opener(ProxyHandler({})) if args.direct else build_opener()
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
