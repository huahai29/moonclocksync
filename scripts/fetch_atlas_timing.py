"""Prepare a fixed, address-free RIPE Atlas NTP replay from historical results."""

import argparse
from decimal import Decimal, localcontext
import hashlib
import time
from ipaddress import IPv4Address
import json
from pathlib import Path
from urllib.parse import parse_qsl, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener


HOST = "atlas.ripe.net"
MEASUREMENT = 80845985
START, STOP = 1730419200, 1730422800
ORIGIN = Decimal(3939408000)
ENDPOINT = f"/api/v2/measurements/{MEASUREMENT}/results/"
URL = f"https://{HOST}{ENDPOINT}?start={START}&stop={STOP}"
LIMIT = 1024 * 1024
SHA256 = "ddfef4236b13f6b735b6ba53d14910c8236932c8d92e1355e961aa43374f6846"


def check_url(url):
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or parsed.netloc.lower() not in (HOST, HOST + ":443")
            or parsed.path != ENDPOINT or parsed.fragment
            or sorted(parse_qsl(parsed.query, keep_blank_values=True))
            != [("start", str(START)), ("stop", str(STOP))]):
        raise ValueError("Expected the pinned Atlas result URL")


class AtlasRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        check_url(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("Duplicate JSON key")
    return result


def invalid_number(_):
    raise ValueError("Non-finite number")


def relative_seconds(value):
    if value is None:
        return None
    if type(value) not in (int, Decimal):
        raise ValueError("Invalid timestamp type")
    # Subtract at source precision before the first binary64 conversion.
    with localcontext() as context:
        context.prec = 40
        stamp = Decimal(value)
        if (not stamp.is_finite() or stamp < 0 or stamp >= 2**32
                or stamp.as_tuple().exponent < -24):
            raise ValueError("Invalid NTP timestamp")
        return float(stamp - ORIGIN)


def packet(record, reply):
    if not isinstance(reply, dict):
        raise ValueError("Invalid NTP reply")
    if "x" in reply:
        if reply != {"x": "*"}:
            raise ValueError("Unexpected timeout record")
        return {"timeout": True, "mode": "", "li": "", "stratum": 0}
    mode = reply.get("mode", record.get("mode"))
    li = reply.get("li", record.get("li"))
    level = reply.get("stratum", record.get("stratum"))
    if (type(level) is not int or not 0 <= level <= 255
            or not isinstance(mode, str) or not isinstance(li, str)):
        raise ValueError("Invalid protocol metadata")
    # Whitelist protocol attributes; omit all source/destination metadata.
    return {
        "timeout": False,
        "mode": "server" if mode == "server" else "other",
        "li": li if li in ("no", "59", "61") else "unknown",
        "stratum": level,
        "sent": relative_seconds(reply.get("origin-ts")),
        "received": relative_seconds(reply.get("receive-ts")),
        "transmit": relative_seconds(reply.get("transmit-ts")),
        "arrival": relative_seconds(reply.get("final-ts")),
    }


def normalize(blob):
    if not 0 < len(blob) <= LIMIT:
        raise ValueError("Unexpected input size")
    data = json.loads(blob.decode("utf-8"), parse_float=Decimal,
                      parse_constant=invalid_number, object_pairs_hook=unique_fields)
    if not isinstance(data, list) or not 1 <= len(data) <= 1024:
        raise ValueError("Expected an array of measurements")
    rows = {}
    for record in data:
        if (not isinstance(record, dict) or record.get("type") != "ntp"
                or type(record.get("msm_id")) is not int or record["msm_id"] != MEASUREMENT
                or type(record.get("af")) is not int or record["af"] != 4
                or record.get("proto") != "UDP"):
            raise ValueError("Unexpected Atlas measurement")
        probe, epoch = record.get("prb_id"), record.get("timestamp")
        if (type(probe) is not int or probe <= 0 or type(epoch) is not int
                or not START <= epoch < STOP):
            raise ValueError("Invalid probe or timestamp")
        try:
            host = IPv4Address(str(record.get("dst_addr")))
        except ValueError:
            raise ValueError("Invalid destination") from None
        replies = record.get("result")
        if not isinstance(replies, list) or not 1 <= len(replies) <= 32:
            raise ValueError("Invalid reply list")
        key = (host, probe, epoch)
        if key in rows:
            raise ValueError("Duplicate observation")
        rows[key] = [packet(record, reply) for reply in replies]
    servers = sorted({key[0] for key in rows})
    probes = sorted({key[1] for key in rows})
    records = [
        {"server": servers.index(host) + 1, "probe": probes.index(probe) + 1,
         "second": epoch - START, "packets": rows[(host, probe, epoch)]}
        for host, probe, epoch in sorted(rows)
    ]
    return (json.dumps(records, sort_keys=True, separators=(",", ":"), allow_nan=False)
            + "\n").encode("ascii")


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


def prepare(opener, output):
    if output.exists():
        raise ValueError("Expected a new directory")
    with opener.open(URL, timeout=30) as response:
        check_url(response.geturl())
        payload = normalize(limited_read(response, LIMIT))
    if hashlib.sha256(payload).hexdigest() != SHA256:
        raise ValueError("Normalized Atlas data changed")
    output.mkdir()
    with (output / "timing.json").open("xb") as stream:
        stream.write(payload)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new output directory")
    parser.add_argument("--direct", action="store_true", help="connect without a proxy")
    args = parser.parse_args()
    try:
        opener = build_opener(AtlasRedirect(), ProxyHandler({}) if args.direct else ProxyHandler())
        prepare(opener, args.output)
    except Exception as exc:
        # Raw transport and parsing errors may contain sensitive source data.
        parser.error(f"Atlas download or verification failed ({type(exc).__name__}). "
                     "Check connectivity, output path and pinned fixture.")
    print(f"Verified timing.json, SHA-256 {SHA256}")


if __name__ == "__main__":
    main()
