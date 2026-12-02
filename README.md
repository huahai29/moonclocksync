# MoonClockSync

MoonClockSync aligns two device logs after a test run. Use a controller log as the reference and map a second device's timestamps onto it, then read the command and measured response on one timeline.

The calibration, pulse matching, CSV processing, and verification run in MoonBit. The CLI uses the JavaScript target and Node.js for file I/O. It works offline with no runtime packages.

## Run

Use the [MoonBit SDK](https://www.moonbitlang.com/download/) and Node.js 22.3 or later. The example contains synthetic controller and current-sensor events.

```sh
moon run --target js cmd/main -- align examples/reference.csv examples/device.csv timeline.csv
moon run --target js cmd/main -- verify examples/reference.csv examples/device.csv
moon test --target js
```

`align` writes the timeline to a new path on a local filesystem that supports hard links. It prints a JSON report with the model, estimated drift in ppm, pulse counts, rejected IDs, the outlier cutoff, and the observed calibration interval. An existing output file is protected. Invalid input or a failed calibration exits with status 2 and reports the problem on stderr.

`align` uses a single clock rate by default. To model gradual changes in drift, add `--piecewise` after the output path.

```sh
moon run --target js cmd/main -- align reference.csv device.csv timeline.csv --piecewise
```

Piecewise calibration measures the median residual in each of 12 equal time windows, keeping windows with at least eight usable pulses. It needs at least three such windows. The report includes the resulting correction knots. The model interpolates between knots and extends the global rate past either end. Use the single-rate model for short logs or when extrapolation accuracy matters most.

`verify` compares a fixed offset, an ordinary offset-and-drift fit, and the same piecewise model used by `align --piecewise`. It measures errors on three independently held-out sets, using every fifth pulse, the middle 20% as a simulated gap, and the final 20% as an extrapolation test. Errors are absolute differences between paired pulses in milliseconds. If there are too few populated windows, the report gives the reason and still returns the two baseline scores.

## CSV contract

| Column | Meaning |
| --- | --- |
| `pulse_id` | The same identifier on both devices means the same physical event. Each nonempty ID must be unique within its own log. |
| `device_time_s` | A finite number of seconds on the device's own clock. |
| `event` | Optional label. An ordinary event has an empty pulse ID and a nonempty label. |

Header order can vary. Additional columns are ignored. Quoted fields, UTF-8 BOM, CRLF, and LF are supported. Each input may contain up to 100,000 rows and 8 MiB. Pulse IDs present on one device still appear in the timeline. Only matched IDs contribute to calibration. The timeline preserves each event's original timestamp and source, and sorts by calibrated time.

`align` needs at least three shared pulses with distinct timestamps. With at least six matches, it estimates the initial rate from the median slope of disjoint early/late pairs, screens residuals with a median-absolute-deviation threshold of at least 1 ms, then refits the inliers. With three to five matches, it uses the linear fit directly. `verify` needs at least eight shared pulses.

Use one uninterrupted timebase per file. A clock reset or variable-rate drift can require separate intervals. Estimates beyond the shared pulse interval are extrapolations. The calibration can quantify agreement between recorded pulse times. Device- or channel-specific acquisition latency requires separate measurement.

## Real-data acceptance

[International Brain Laboratory session ZM_2240, 2020-01-21/001](https://ibl.flatironinstitute.org/public/mainenlab/Subjects/ZM_2240/2020-01-21/001/raw_ephys_data/) includes 4,774 rising-edge pulses recorded on channel 6 by each of two probes, spanning about 79.5 minutes. Assign IDs in time order after checking the pairing against IBL's published probe-to-session mappings. Keep the original per-probe times as the inputs. Reproduce the fixture and the holdout report with Python 3.10 or later and the MoonBit CLI. The fetch script uses the published mappings to confirm the pulse correspondence and exports the original device times.

```sh
python scripts/fetch_ibl_pulses.py ibl-pulses
moon run --target js cmd/main -- verify ibl-pulses/probe01.csv ibl-pulses/probe00.csv
```

| Held-out data | Offset only, median / max | Offset and drift, median / max | Piecewise, median / max |
| --- | --- | --- | --- |
| Every fifth pulse (955) | 1.567 / 3.167 ms | 0.033 / 0.209 ms | 0.012 / 0.191 ms |
| Middle fifth (955) | 0.633 / 1.267 ms | 0.027 / 0.065 ms | 0.011 / 0.039 ms |
| Final fifth (955) | 3.033 / 3.500 ms | 0.062 / 0.300 ms | 0.065 / 0.296 ms |

[IBL's synchronization implementation](https://docs.internationalbrainlab.org/_modules/ibllib/ephys/sync_probes.html) describes the arrays and the published time mappings. The figures above apply to this recording. The example CSVs in the repository are synthetic.

The CSV state machine was adapted from [moonplacement](https://github.com/huahai29/moonplacement) under the MIT license.
