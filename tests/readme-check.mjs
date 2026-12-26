#!/usr/bin/env node
/*
 * Verify documentation links, option table completeness, and README quick-start commands.
 */

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const moon = process.env.MOON || (process.platform === 'win32' ? 'moon.exe' : 'moon');

function checkMarkdownLinks(relPath) {
  const full = join(root, relPath);
  const text = readFileSync(full, 'utf8');
  const linkRe = /\[[^\]]+\]\(([^)]+)\)/g;
  let checked = 0;
  for (const match of text.matchAll(linkRe)) {
    const raw = match[1].trim();
    if (!raw || /^https?:\/\//i.test(raw) || raw.startsWith('mailto:')) {
      continue;
    }
    const [path, section] = raw.split('#');
    const resolved = path ? resolve(dirname(full), decodeURIComponent(path)) : full;
    assert.ok(existsSync(resolved), relPath + ' has a broken local link ' + raw);
    if (section && resolved.endsWith('.md')) {
      const markdown = path ? readFileSync(resolved, 'utf8') : text;
      const headings = [...markdown.matchAll(/^#{1,6} +(.+)$/gm)].map(match =>
        match[1].toLowerCase().replace(/[^\p{L}\p{N} _-]/gu, '').replaceAll(' ', '-'));
      assert.ok(headings.includes(decodeURIComponent(section)), relPath + ' has a broken section link ' + raw);
    }
    checked += 1;
  }
  return checked;
}

function checkOptionsDocumented() {
  const optionsSrc = readFileSync(join(root, 'options.mbt'), 'utf8');
  const structBlock = optionsSrc.match(/pub\(all\)\s+struct\s+CalibrationOptions\s*\{([\s\S]*?)\}/);
  assert.ok(structBlock, 'Could not locate CalibrationOptions struct in options.mbt');
  const fields = [...structBlock[1].matchAll(/^\s*([a-z_][a-z0-9_]*)\s*:/gm)].map(m => m[1]);
  assert.ok(fields.length >= 8, `Expected >= 8 CalibrationOptions fields, got ${fields.length}`);
  const manual = readFileSync(join(root, 'docs/使用手册.md'), 'utf8');
  for (const field of fields) {
    assert.ok(manual.includes(`\`${field}\``), `docs/使用手册.md is missing CalibrationOptions field: ${field}`);
  }
  return fields.length;
}

function runCli(...args) {
  return runExpecting(0, ...args);
}

function runExpecting(status, ...args) {
  const completed = spawnSync(moon, ['run', '--target', 'js', 'cmd/main', '--', ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 90_000,
  });
  assert.equal(completed.status, status, `${args.join(' ')} failed: ${completed.stderr}`);
  return completed.stdout;
}

// Execute the literal README examples, without evaluating shell text.
// Only known output positions are redirected into the private test directory.
function runReadmeExamples(work) {
  mkdirSync(work);
  const markdown = readFileSync(join(root, 'README.md'), 'utf8');
  const prefix = 'moon run --target js cmd/main -- ';
  const commands = markdown.split(/\r?\n/).filter(line => line.startsWith(prefix));
  assert.deepEqual(commands.map(line => line.slice(prefix.length)), [
    'align examples/reference.csv examples/device.csv timeline.csv --receipt --report-out report.json',
    'verify-receipt report.json timeline.csv',
    'align examples/reference.csv examples/device.csv --bundle-out capture-01',
    'verify-receipt capture-01/report.json capture-01/timeline.csv',
    'demo --html --report-out demo.html',
    'help sync',
  ]);
  const names = new Set(['timeline.csv', 'report.json', 'demo.html']);
  const results = new Map();
  for (const line of commands) {
    const args = line.slice(prefix.length).split(' ').map(arg =>
      names.has(arg) || arg === 'capture-01' || arg.startsWith('capture-01/') ? join(work, arg) : arg);
    const result = runCli(...args);
    if (args[0] === 'align') assert.equal(result, '');
    if (args[0] === 'verify-receipt') assert.equal(JSON.parse(result).passed, true);
    results.set(args[0], result);
  }
  assert.deepEqual(readFileSync(join(work, 'capture-01', 'timeline.csv')), readFileSync(join(work, 'timeline.csv')));
  assert.equal(results.get('demo'), '');
  assert.match(results.get('help'), /--report-out/);
  const model = JSON.parse(readFileSync(join(work, 'report.json'), 'utf8'));
  assert.equal(model.matched_pulses, 10);
  assert.ok(Math.abs(model.drift_ppm - 50) < 1e-3);
  assert.match(readFileSync(join(work, 'timeline.csv'), 'utf8'), /43\.07155/);
  assert.match(readFileSync(join(work, 'demo.html'), 'utf8'), /三设备故障复验/);
}

function checkQuickStartCommands() {
  // Windows TEMP may contain an 8.3 alias such as RUNNER~1. Give the CLI
  // the actual directory path, keeping its output-path checks enabled.
  const work = mkdtempSync(join(realpathSync.native(tmpdir()), 'moonclocksync-readme-'));
  try {
    runReadmeExamples(join(work, 'readme'));
    assert.match(runCli('demo', '--html'), /三设备故障复验/);
    const traced = JSON.parse(runCli('trace-sync', 'PLC', 'examples/sync-marks.csv', 'Camera', '55',
      '--max-rate-ppm', '50', '--anchor-error-ms', '0.05', '--max-error-ms', '1'));
    assert.equal(traced.report.events[0].worst_error_ms, 0.55);
    assert.deepEqual(traced.lower_path.filter(n => n.mark_line).map(n => n.mark_line), [11, 6, 5, 2]);
    const design = ['plan', '7200', '--max-rate-ppm', '50', '--max-error-ms', '1', '--anchor-error-ms', '0.05'];
    const plan = JSON.parse(runCli(...design));
    assert.equal(plan.recommended.markers, 191);
    const loss = JSON.parse(runExpecting(3, ...design, '--max-consecutive-losses', '1', '--markers', '191'));
    assert.equal(loss.recommended.markers, 380);
    assert.equal(loss.candidate.within_budget, false);
    const timeline = join(work, 'timeline.csv');
    const aligned = JSON.parse(runCli('align', 'examples/reference.csv', 'examples/device.csv', timeline, '--receipt'));
    assert.equal(aligned.receipt.bytes, readFileSync(timeline).length);
    assert.equal(aligned.receipt.file_synced, true);
    assert.deepEqual(JSON.parse(runCli('inspect-staging', work)).entries, []);
    assert.equal(aligned.matched_pulses, 10);
    assert.ok(Math.abs(aligned.drift_ppm - 50.0) < 1e-3);

    const verified = JSON.parse(runCli('verify', 'examples/reference.csv', 'examples/device.csv'));
    assert.equal(verified.matched_pulses, 10);

    const reportPath = join(work, 'alignment.json');
    writeFileSync(reportPath, JSON.stringify(aligned), 'utf8');
    assert.equal(JSON.parse(runCli('verify-receipt', reportPath, timeline)).passed, true);
    const joint = ['sync', 'PLC', 'examples/sync-marks.csv', 'examples/sync-events.csv',
      '--max-rate-ppm', '50', '--anchor-error-ms', '0.05', '--max-error-ms', '1'];
    assert.match(runCli(...joint, '--html'), /多设备联合校准/);
    const sync = JSON.parse(runCli(...joint, join(work, 'joint.csv'), '--receipt'));
    assert.equal(sync.events[2].worst_error_ms, 0.55);
    const compact = JSON.parse(runCli(...joint, '--summary'));
    assert.equal(compact.aligned_count, 4);
    assert.equal(compact.worst_event.id, 'frame');
    assert.equal(compact.events, undefined);
    joint[2] = 'examples/sync-faults.csv';
    assert.match(runExpecting(4, ...joint, '--html'), /冲突回路/);
    const network = ['network', 'examples/network-marks.csv', 'examples/network-queries.csv',
      '--max-rate-ppm', '50', '--anchor-error-ms', '0.05'];
    const delays = JSON.parse(runCli(...network));
    assert.equal(delays.status, 'passed');
    assert.ok(Math.abs(delays.delays[0].upper_ms - 6.3003) < 1e-11);
    assert.match(runCli(...network, '--html'), /<details class="pass">/);
    network[2] = 'examples/network-faults.csv';
    assert.equal(JSON.parse(runExpecting(3, ...network)).delays[1].status, 'insufficient');
    const appliedOut = join(work, 'converted.csv');
    const applied = JSON.parse(runCli('apply', reportPath, 'examples/device.csv', appliedOut));
    assert.equal(applied.applied_rows, 11);
    const checked = JSON.parse(
      runCli('check-model', reportPath, 'examples/check-reference.csv', 'examples/check-device.csv', '--max-error-ms', '3'),
    );
    assert.equal(checked.passed, true);
    assert.equal(checked.worst_pulse.pulse_id, 'v4');
    assert.ok(Math.abs(checked.worst_pulse.signed_error_ms + 3) < 1e-9);

    const edges = JSON.parse(
      runCli('match-edges', 'examples/edge-reference.csv', 'examples/edge-device.csv', 'examples/edge-anchors.csv', '5'),
    );
    assert.equal(edges.trusted_pairs, 2);
    assert.equal(edges.inferred_pairs, 2);

    const edgeTimeline = join(work, 'edge-timeline.csv');
    const alignedEdges = JSON.parse(
      runCli(
        'align-edges',
        'examples/edge-reference.csv',
        'examples/edge-device.csv',
        'examples/edge-anchors.csv',
        '5',
        edgeTimeline,
      ),
    );
    assert.equal(alignedEdges.calibration.matched_pulses, 4);

    const checks = ['examples/audit-reference.csv', 'examples/audit-device.csv'];
    const limits = ['--max-error-ms', '1', '--max-rate-ppm', '100', '--anchor-error-ms', '0.05'];
    const train = ['examples/reference.csv', 'examples/device.csv'];
    const strict = JSON.parse(runCli('align', ...train, join(work, 'strict.csv'),
      '--strict', '--evidence', ...checks, ...limits));
    assert.equal(strict.audit.status, 'passed');
    const scope = ['examples/nominal-model.json', ...checks, '--training', ...train,
      '--events', 'examples/device.csv', '--independent', ...limits];
    const audit = JSON.parse(runCli('audit', ...scope));
    assert.equal(audit.training_checked, true);
    assert.equal(audit.events.passed, 1);
    const point = JSON.parse(runCli('explain', ...scope, '--event', '1')).event;
    assert.equal(point.left.pulse_id, 'm3');
    assert.equal(point.right.pulse_id, 'm4');
    assert.ok(Math.abs(point.bounds.worst_error_ms - 0.3535) < 1e-8);
    const diff = JSON.parse(runCli('diff', 'examples/shifted-model.json', ...scope));
    assert.equal(diff.newly_passed, 1);
    assert.ok(Math.abs(diff.max_abs_shift_ms - 4) < 1e-8);
    const probe = JSON.parse(runCli('probe-edges', 'examples/edge-reference.csv',
      'examples/edge-device.csv', '--max-rate-ppm', '50', '--anchor-error-ms', '5'));
    assert.equal(probe.feasible_count, 7);
    assert.equal(probe.maximum_count, 1);
    const sessions = JSON.parse(runCli('align-sessions', 'examples/session-reference.csv',
      'examples/session-device.csv', join(work, 'sessions.csv')));
    assert.equal(sessions.sessions.length, 2);
    const reuse = JSON.parse(runCli('apply', 'examples/nominal-model.json', 'examples/measurements.csv',
      join(work, 'reused.csv'), '--strict', '--evidence', ...checks, '--training', ...train, ...limits));
    assert.equal(reuse.applied_rows, 3);
    assert.equal(reuse.audit.events.passed, 3);
    const blocked = join(work, 'blocked.csv');
    const gap = JSON.parse(runExpecting(4, 'apply', 'examples/nominal-model.json', 'examples/device.csv',
      blocked, '--strict', '--evidence', ...checks, '--training', ...train, ...limits));
    assert.equal(gap.audit.events.insufficient, 2);
    assert.equal(gap.audit.events.first_issue.label, 'p7');
    assert.equal(existsSync(blocked), false);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

const markdownFiles = [
  'README.md',
  'CHANGELOG.md',
  'CONTRIBUTING.md',
  'ROADMAP.md',
  'THIRD_PARTY_NOTICES.md',
  ...readdirSync(join(root, 'docs'))
    .filter(name => name.endsWith('.md'))
    .map(name => join('docs', name)),
];
let totalLinks = 0;
for (const file of markdownFiles) {
  totalLinks += checkMarkdownLinks(file);
}
const optionCount = checkOptionsDocumented();
checkQuickStartCommands();
console.log(`README/docs checks passed: ${markdownFiles.length} docs, ${totalLinks} local links, ${optionCount} options, 33 CLI flows.`);
