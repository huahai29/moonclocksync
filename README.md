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

### Automatic model selection

Add `--auto` after the output path to select a model using the current recording's holdouts.

```sh
moon run --target js cmd/main -- align reference.csv device.csv timeline.csv --auto
```

Auto selects piecewise if its median and P95 match or improve on the screened linear fit in both interior holdouts and its P95 improves by at least 10% and 1 microsecond in at least one. Device rows outside the usable anchor interval also require compatible results from the corresponding first or last holdout and an extrapolation distance within that holdout's tested range. Otherwise it uses the screened linear fit. The JSON includes the choice, the reason, and the holdout scores when available. Auto uses those scores to choose a model for this recording. Independent recordings are needed to estimate accuracy on new data.

Every alignment report includes the number of usable anchors, the largest gap and median anchor spacing, and the count and maximum distance of device rows before or after the anchor interval. It also counts device rows strictly inside gaps longer than five times the median spacing. Piecewise reports count device rows between the first and last correction knots. These diagnostics describe sampling coverage and are separate from measured holdout error.

### Validation

`verify` reports median, nearest-rank P95, and maximum absolute error in milliseconds. It independently holds out every fifth pulse, the middle 20%, the first 20%, and the last 20%. The first and last blocks exercise extrapolation in both directions. The screened linear and piecewise models use the same screened training anchors in each split, and all held-out pulses are scored. The ordinary fixed-offset and linear scores are also available as baselines. A split with too few populated windows reports why the piecewise score is unavailable.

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

| Held-out data | Screened linear, median / P95 | Piecewise, median / P95 |
| --- | --- | --- |
| Every fifth pulse (955) | 0.033 / 0.179 ms | 0.012 / 0.066 ms |
| Middle fifth (955) | 0.027 / 0.052 ms | 0.011 / 0.028 ms |
| First fifth (954) | 0.076 / 0.132 ms | 0.037 / 0.093 ms |
| Final fifth (955) | 0.062 / 0.281 ms | 0.065 / 0.277 ms |

On this fixture, auto selects piecewise for the observed interval. Adding a device event beyond the final usable pulse selects linear because the piecewise median error increases on the final holdout.

[IBL's synchronization implementation](https://docs.internationalbrainlab.org/_modules/ibllib/ephys/sync_probes.html) describes the arrays and the published time mappings. The figures above apply to this recording. The example CSVs in the repository are synthetic.

The CSV state machine was adapted from [moonplacement](https://github.com/huahai29/moonplacement) under the MIT license.
