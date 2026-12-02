"""Prepare the public IBL acceptance fixture without numeric dependencies."""

import argparse
import ast
from bisect import bisect_right
from concurrent.futures import ThreadPoolExecutor
import csv
from pathlib import Path
from struct import iter_unpack
from urllib.request import ProxyHandler, build_opener


SESSION = (
    "https://ibl.flatironinstitute.org/public/mainenlab/Subjects/"
    "ZM_2240/2020-01-21/001/raw_ephys_data/"
)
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


def load_array(opener, url):
    with opener.open(url, timeout=30) as response:
        blob = response.read(512 * 1024 + 1)
    if len(blob) > 512 * 1024 or blob[:8] != b"\x93NUMPY\x01\x00":
        raise ValueError(f"Unexpected NPY file: {url}")
    end = 10 + int.from_bytes(blob[8:10], "little")
    metadata = ast.literal_eval(blob[10:end].decode("ascii"))
    formats = {"<f8": "<d", "<i8": "<q", "<u8": "<Q"}
    if metadata["fortran_order"] or metadata["descr"] not in formats:
        raise ValueError(f"Unsupported NPY layout: {url}")
    return [value for value, in iter_unpack(formats[metadata["descr"]], blob[end:])]


def read_probe(opener, probe):
    channels, polarities, times, mapping = (
        load_array(opener, SESSION + probe + "/" + name) for name in SOURCES[probe]
    )
    pulses = [
        time
        for channel, sign, time in zip(channels, polarities, times, strict=True)
        if channel == 6 and sign == 1
    ]
    if len(pulses) != 4774 or any(
        not 0.98 < later - earlier < 1.02
        for earlier, later in zip(pulses, pulses[1:])
    ):
        raise ValueError(f"{probe}: unexpected sync pulse sequence")

    local = mapping[::2]
    session = mapping[1::2]
    mapped = []
    for time in pulses:
        index = max(0, min(len(local) - 2, bisect_right(local, time) - 1))
        fraction = (time - local[index]) / (local[index + 1] - local[index])
        mapped.append(session[index] + fraction * (session[index + 1] - session[index]))
    return pulses, mapped


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new directory for the two CSV files")
    parser.add_argument("--direct", action="store_true", help="connect without a proxy")
    args = parser.parse_args()
    if args.output.exists():
        parser.error(f"output directory already exists: {args.output}")
    opener = build_opener(ProxyHandler({})) if args.direct else build_opener()
    with ThreadPoolExecutor(max_workers=2) as executor:
        first, second = executor.map(lambda probe: read_probe(opener, probe), SOURCES)
    delta = max(abs(a - b) for a, b in zip(first[1], second[1], strict=True))
    if delta >= 0.001:
        raise ValueError(f"Published time mappings disagree by {delta * 1000:.6f} ms")

    args.output.mkdir()
    for probe, (times, _) in zip(SOURCES, (first, second), strict=True):
        with (args.output / f"{probe}.csv").open("x", newline="", encoding="ascii") as handle:
            writer = csv.writer(handle, lineterminator="\n")
            writer.writerow(("pulse_id", "device_time_s"))
            writer.writerows(enumerate(times, 1))
    print(f"Exported {len(first[0])} paired pulses; mapping delta at most {delta * 1000:.6f} ms")


if __name__ == "__main__":
    main()
