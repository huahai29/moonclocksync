#!/usr/bin/env node
/*
 * Cross-platform consistency manifest for MoonClockSync.
 *
 * Runs the same deterministic fixture suite on every CI operating system and
 * records canonical digests (LF newlines, sorted JSON keys, 15 significant
 * digits for floating-point numbers) plus raw byte digests.
 */

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const artifacts = join(root, 'artifacts', 'consistency');
const SIGNIFICANT = 15;
const moon = process.env.MOON || (process.platform === 'win32' ? 'moon.exe' : 'moon');

const digest = text => createHash('sha256').update(text, 'utf8').digest('hex');

function canonicalNumber(text) {
  const value = Number(text);
  if (!Number.isFinite(value)) return text.trim();
  return Number(value.toPrecision(SIGNIFICANT)).toString();
}

function normalizeLineEndings(text) {
  return text.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
}

function canonicalJson(value) {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(',')}]`;
  if (value && typeof value === 'object') {
    const keys = Object.keys(value).sort();
    return `{${keys.map(key => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(',')}}`;
  }
  if (typeof value === 'number') {
    if (!Number.isFinite(value)) return JSON.stringify(String(value));
    return Number(value.toPrecision(SIGNIFICANT)).toString();
  }
  return JSON.stringify(value);
}

function canonicalCsv(text) {
  const lines = normalizeLineEndings(text).trimEnd().split('\n');
  return lines
    .map((line, index) => {
      if (index === 0) return line;
      const fields = [];
      let cell = '';
      let quoted = false;
      for (let i = 0; i < line.length; i += 1) {
        const ch = line[i];
        if (quoted) {
          if (ch === '"' && line[i + 1] === '"') {
            cell += '""';
            i += 1;
          } else if (ch === '"') {
            quoted = false;
            cell += ch;
          } else {
            cell += ch;
          }
        } else if (ch === '"') {
          quoted = true;
          cell += ch;
        } else if (ch === ',') {
          fields.push(cell);
          cell = '';
        } else {
          cell += ch;
        }
      }
      fields.push(cell);
      // Columns 0 (aligned_time_s) and 2 (device_time_s) are numeric.
      if (fields.length >= 3) {
        fields[0] = canonicalNumber(fields[0]);
        fields[2] = canonicalNumber(fields[2]);
      }
      return fields.join(',');
    })
    .join('\n');
}

function runCli(...args) {
  const completed = spawnSync(moon, ['run', '--target', 'js', 'cmd/main', '--', ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 90_000,
  });
  if (completed.error) throw completed.error;
  if (completed.status !== 0) {
    throw new Error(`CLI failed (${completed.status}) for ${args.join(' ')}: ${completed.stderr}`);
  }
  return completed.stdout;
}

function readToolchainPin() {
  try {
    return readFileSync(join(root, '.moonbit-version'), 'utf8').trim();
  } catch {
    return 'unknown';
  }
}

function writeCurvedFixtures(work) {
  const refLines = ['pulse_id,device_time_s,event'];
  const devLines = ['pulse_id,device_time_s,event'];
  for (let i = 0; i < 240; i += 1) {
    const r = 18.0 + i * 1.00004 + i * i * 0.00000025;
    refLines.push(`${i},${r},`);
    devLines.push(`${i},${i === 40 ? i + 0.025 : i},`);
  }
  devLines.push(',120.5,"sample event, curved"');
  const refPath = join(work, 'curved-ref.csv');
  const devPath = join(work, 'curved-dev.csv');
  writeFileSync(refPath, `${refLines.join('\n')}\n`, 'utf8');
  writeFileSync(devPath, `${devLines.join('\n')}\n`, 'utf8');
  return { refPath, devPath };
}

function collect() {
  mkdirSync(artifacts, { recursive: true });
  // Windows TEMP may contain an 8.3 alias such as RUNNER~1. Give the CLI
  // the actual directory path, keeping its output-path checks enabled.
  const work = mkdtempSync(join(realpathSync.native(tmpdir()), 'moonclocksync-consistency-'));
  try {
    const entries = [];
    const { refPath: curvedRef, devPath: curvedDev } = writeCurvedFixtures(work);

    // 1. Shipped examples align + apply
    const exOut = join(work, 'examples-timeline.csv');
    const exRawJson = runCli('align', 'examples/reference.csv', 'examples/device.csv', exOut);
    const exReport = JSON.parse(exRawJson);
    const exRawCsv = readFileSync(exOut, 'utf8');
    entries.push({
      name: 'examples-align',
      canonical_sha256: {
        json: digest(canonicalJson(exReport)),
        csv: digest(canonicalCsv(exRawCsv)),
      },
      raw_sha256: {
        json: digest(normalizeLineEndings(exRawJson)),
        csv: digest(normalizeLineEndings(exRawCsv)),
      },
      metrics: {
        drift_ppm: exReport.drift_ppm,
        matched_pulses: exReport.matched_pulses,
        usable_pulses: exReport.coverage.usable_pulses,
      },
    });

    // 2. Curved auto calibration (piecewise + outlier screening)
    const autoOut = join(work, 'curved-auto.csv');
    const autoRawJson = runCli('align', curvedRef, curvedDev, autoOut, '--auto');
    const autoReport = JSON.parse(autoRawJson);
    const autoRawCsv = readFileSync(autoOut, 'utf8');
    entries.push({
      name: 'curved-auto',
      canonical_sha256: {
        json: digest(canonicalJson(autoReport)),
        csv: digest(canonicalCsv(autoRawCsv)),
      },
      raw_sha256: {
        json: digest(normalizeLineEndings(autoRawJson)),
        csv: digest(normalizeLineEndings(autoRawCsv)),
      },
      metrics: {
        drift_ppm: autoReport.drift_ppm,
        matched_pulses: autoReport.matched_pulses,
        usable_pulses: autoReport.coverage.usable_pulses,
        selected_model: autoReport.auto_selection.selected_model,
        knot_count: autoReport.model.correction_knots.length,
      },
    });

    // 3. Apply reuse from curved-auto report
    const savedReport = join(work, 'curved-report.json');
    writeFileSync(savedReport, autoRawJson, 'utf8');
    const appliedOut = join(work, 'curved-applied.csv');
    const applyRawJson = runCli('apply', savedReport, curvedDev, appliedOut);
    const applyReport = JSON.parse(applyRawJson);
    const applyRawCsv = readFileSync(appliedOut, 'utf8');
    entries.push({
      name: 'curved-apply',
      canonical_sha256: {
        json: digest(canonicalJson(applyReport)),
        csv: digest(canonicalCsv(applyRawCsv)),
      },
      raw_sha256: {
        json: digest(normalizeLineEndings(applyRawJson)),
        csv: digest(normalizeLineEndings(applyRawCsv)),
      },
      metrics: {
        applied_rows: applyReport.applied_rows,
      },
    });

    // 4. Four-fold verification on curved fixture
    const verRawJson = runCli('verify', curvedRef, curvedDev);
    const verReport = JSON.parse(verRawJson);
    entries.push({
      name: 'curved-verify',
      canonical_sha256: {
        json: digest(canonicalJson(verReport)),
        csv: null,
      },
      raw_sha256: {
        json: digest(normalizeLineEndings(verRawJson)),
        csv: null,
      },
      metrics: {
        matched_pulses: verReport.matched_pulses,
        interleaved_piecewise_p95_ms: verReport.interleaved.piecewise.p95_ms,
        middle_piecewise_p95_ms: verReport.middle_fifth.piecewise.p95_ms,
      },
    });

    // 5. Edge alignment on shipped edge examples
    const edgeOut = join(work, 'edge-timeline.csv');
    const edgeRawJson = runCli(
      'align-edges',
      'examples/edge-reference.csv',
      'examples/edge-device.csv',
      'examples/edge-anchors.csv',
      '5',
      edgeOut,
    );
    const edgeReport = JSON.parse(edgeRawJson);
    const edgeRawCsv = readFileSync(edgeOut, 'utf8');
    entries.push({
      name: 'examples-align-edges',
      canonical_sha256: {
        json: digest(canonicalJson(edgeReport)),
        csv: digest(canonicalCsv(edgeRawCsv)),
      },
      raw_sha256: {
        json: digest(normalizeLineEndings(edgeRawJson)),
        csv: digest(normalizeLineEndings(edgeRawCsv)),
      },
      metrics: {
        trusted_pairs: edgeReport.matching.trusted_pairs,
        inferred_pairs: edgeReport.matching.inferred_pairs,
        drift_ppm: edgeReport.calibration.drift_ppm,
      },
    });

    // 6. Score new pulses with a fixed, serialized model at the exact limit.
    const exModel = join(work, 'examples-model.json');
    writeFileSync(exModel, exRawJson, 'utf8');
    const checkRaw = runCli(
      'check-model', exModel, 'examples/check-reference.csv', 'examples/check-device.csv', '--max-error-ms', '3',
    );
    const checked = JSON.parse(checkRaw);
    entries.push({
      name: 'examples-check-model',
      canonical_sha256: { json: digest(canonicalJson(checked)), csv: null },
      raw_sha256: { json: digest(normalizeLineEndings(checkRaw)), csv: null },
      metrics: {
        matched_pulses: checked.matched_pulses,
        exceeded_pulses: checked.exceeded_pulses,
        max_ms: checked.errors.max_ms,
        worst_id: checked.worst_pulse.pulse_id,
      },
    });

    // 7–13. A lossy marker grid, one shared evidence set, a 4 ms offset error, an ambiguous
    // pairing search and two sessions reusing the same device times.
    function record(name, raw, metrics, csvPath) {
      const value = JSON.parse(raw);
      const csv = csvPath ? readFileSync(csvPath, 'utf8') : null;
      entries.push({
        name,
        canonical_sha256: {
          json: digest(canonicalJson(value)),
          csv: csv === null ? null : digest(canonicalCsv(csv)),
        },
        raw_sha256: {
          json: digest(normalizeLineEndings(raw)),
          csv: csv === null ? null : digest(normalizeLineEndings(csv)),
        },
        metrics: metrics(value),
      });
    }
    const evidence = [
      'examples/audit-reference.csv', 'examples/audit-device.csv',
      '--training', 'examples/reference.csv', 'examples/device.csv',
      '--events', 'examples/device.csv', '--independent', '--max-error-ms', '1',
      '--max-rate-ppm', '100', '--anchor-error-ms', '0.05',
    ];
    record('examples-audit', runCli('audit', exModel, ...evidence),
      v => ({ status: v.status, passed: v.events.passed }));
    record('examples-plan', runCli('plan', '7200', '--max-error-ms', '1', '--max-rate-ppm', '50',
      '--anchor-error-ms', '0.05', '--max-consecutive-losses', '1', '--markers', '380'),
      v => ({ markers: v.recommended.markers, error: v.candidate.worst_error_ms }));
    record('examples-explain', runCli('explain', exModel, ...evidence, '--event', '1'),
      v => ({ position: v.event.position, worst_ms: v.event.bounds.worst_error_ms }));
    record('examples-diff', runCli('diff', 'examples/shifted-model.json', exModel, ...evidence),
      v => ({ newly_passed: v.newly_passed, max_shift_ms: v.max_abs_shift_ms }));
    record('examples-probe', runCli('probe-edges', 'examples/edge-reference.csv',
      'examples/edge-device.csv', '--max-rate-ppm', '50', '--anchor-error-ms', '5'),
      v => ({ feasible_count: v.feasible_count, maximum_count: v.maximum_count }));
    record('examples-network', runCli('network', 'examples/network-marks.csv',
      'examples/network-queries.csv', '--max-rate-ppm', '50', '--anchor-error-ms', '0.05'),
      v => ({ clocks: v.clocks, low: v.delays[0].lower_ms, high: v.delays[0].upper_ms }));
    const jointOut = join(work, 'joint.csv');
    record('examples-sync', runCli('sync', 'PLC', 'examples/sync-marks.csv',
      'examples/sync-events.csv', jointOut, '--max-rate-ppm', '50', '--anchor-error-ms', '0.05',
      '--max-error-ms', '1'), v => ({ clocks: v.devices.length, worst: v.events[2].worst_error_ms }), jointOut);
    record('examples-sync-summary', runCli('sync', 'PLC', 'examples/sync-marks.csv',
      'examples/sync-events.csv', '--summary', '--max-rate-ppm', '50', '--anchor-error-ms', '0.05',
      '--max-error-ms', '1'), v => ({ events: v.aligned_count, worst: v.worst_event.worst_error_ms }));
    record('examples-trace-sync', runCli('trace-sync', 'PLC', 'examples/sync-marks.csv',
      'Camera', '55', '--max-rate-ppm', '50', '--anchor-error-ms', '0.05', '--max-error-ms', '1'),
    v => ({ lower: v.lower_path.length, upper: v.upper_path.length }));
    record('examples-demo', runCli('demo'),
      v => ({ line: v.change.line, before: v.before.reason, after: v.after.status }));
    record('command-catalogue', runCli('help', '--json'),
      v => ({ schema: v.schema_version, commands: v.commands.length }));
    const alignmentReport = join(work, 'saved-report.json');
    const savedCsv = join(work, 'saved-csv.csv');
    assert.equal(runCli('align', 'examples/reference.csv', 'examples/device.csv', savedCsv,
      '--report-out', alignmentReport), '');
    record('align-report-file', readFileSync(alignmentReport, 'utf8'),
      v => ({ matched: v.matched_pulses }), savedCsv);
    const bundle = join(work, 'bundle');
    assert.equal(runCli('align', 'examples/reference.csv', 'examples/device.csv',
      '--bundle-out', bundle), '');
    const bundledCsv = join(bundle, 'timeline.csv');
    assert.deepEqual(readFileSync(bundledCsv), readFileSync(savedCsv));
    record('align-bundle', readFileSync(join(bundle, 'report.json'), 'utf8'),
      v => ({ method: v.receipt.method, matched: v.matched_pulses }), bundledCsv);
    const sessionOut = join(work, 'session-timeline.csv');
    record('examples-sessions', runCli('align-sessions', 'examples/session-reference.csv',
      'examples/session-device.csv', sessionOut), v => ({ sessions: v.sessions.length }), sessionOut);

    const manifest = {
      manifest: 'moonclocksync.consistency.v1',
      platform: process.platform,
      arch: process.arch,
      node: process.version,
      moonc: readToolchainPin(),
      fixtures: entries,
      canonical_sha256: digest(
        entries
          .map(e => `${e.name}:${e.canonical_sha256.json}:${e.canonical_sha256.csv ?? 'none'}`)
          .join('|'),
      ),
    };
    const file = join(artifacts, `manifest-${process.platform}-${process.arch}.json`);
    writeFileSync(file, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
    return { file, manifest };
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

const { file, manifest } = collect();
console.log(`consistency manifest: ${file}`);
console.log(`platform ${manifest.platform}/${manifest.arch} node ${manifest.node} moonc ${manifest.moonc}`);
for (const entry of manifest.fixtures) {
  console.log(
    `  ${entry.name.padEnd(22)} json=${entry.canonical_sha256.json.slice(0, 12)} ` +
      `csv=${entry.canonical_sha256.csv ? entry.canonical_sha256.csv.slice(0, 12) : 'none'.padEnd(12)}`,
  );
}
console.log(`canonical ${manifest.canonical_sha256.slice(0, 16)}`);
