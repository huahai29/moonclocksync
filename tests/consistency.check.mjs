#!/usr/bin/env node
/*
 * Compare cross-platform consistency manifests produced by tests/consistency.mjs.
 *
 *   node tests/consistency.check.mjs artifacts/consistency [--require-platforms=win32,linux]
 */

import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

import { fixtureDigest } from './fixture-digest.mjs';
const TOLERANCE = 1e-12;
const HEX64 = /^[a-f0-9]{64}$/;

function validateManifest(manifest, name) {
  const fail = message => {
    throw new Error(`${name}: ${message}`);
  };
  if (manifest?.manifest !== 'moonclocksync.consistency.v1') fail('unsupported manifest format');
  if (typeof manifest.platform !== 'string' || !manifest.platform || typeof manifest.arch !== 'string' || !manifest.arch) {
    fail('platform/arch missing');
  }
  if (!Array.isArray(manifest.fixtures) || !manifest.fixtures.length) fail('fixtures missing or empty');
  if (typeof manifest.canonical_sha256 !== 'string' || !HEX64.test(manifest.canonical_sha256)) {
    fail('invalid manifest SHA-256');
  }
  const names = new Set();
  for (const entry of manifest.fixtures) {
    if (!entry || typeof entry.name !== 'string' || !entry.name || names.has(entry.name)) {
      fail('fixture names missing or duplicated');
    }
    names.add(entry.name);
    for (const field of ['canonical_sha256', 'raw_sha256']) {
      if (typeof entry[field]?.json !== 'string' || !HEX64.test(entry[field].json)) {
        fail(`${entry.name}.${field}.json: invalid SHA-256`);
      }
      if (entry[field]?.csv !== null && (typeof entry[field]?.csv !== 'string' || !HEX64.test(entry[field].csv))) {
        fail(`${entry.name}.${field}.csv: invalid SHA-256`);
      }
    }
    if (!entry.metrics || typeof entry.metrics !== 'object') fail(`${entry.name}: metrics missing`);
  }
  if (fixtureDigest(manifest.fixtures) !== manifest.canonical_sha256) fail('manifest digest mismatch');
}

function options(args) {
  let directory;
  let required = [];
  for (const arg of args) {
    if (arg.startsWith('--require-platforms=')) {
      if (required.length) throw new Error('required platform list specified more than once');
      required = arg.slice('--require-platforms='.length).split(',');
      if (required.some(v => !/^[a-z0-9_-]+$/.test(v)) || new Set(required).size !== required.length) {
        throw new Error('invalid required platform list');
      }
    } else if (arg.startsWith('--')) {
      throw new Error(`unknown option: ${arg}`);
    } else if (directory) {
      throw new Error('expected one manifest directory');
    } else {
      directory = arg;
    }
  }
  return { directory: directory || join(process.cwd(), 'artifacts', 'consistency'), required };
}

function load(directory) {
  const files = readdirSync(directory).filter(name => name.startsWith('manifest-') && name.endsWith('.json'));
  if (!files.length) throw new Error(`no manifests under ${directory}`);
  return files.map(name => {
    const path = join(directory, name);
    if (!statSync(path).isFile()) throw new Error(`${path} is not a file`);
    const manifest = JSON.parse(readFileSync(path, 'utf8'));
    validateManifest(manifest, name);
    return { name, manifest };
  });
}

function numericDifference(left, right, path, differences) {
  if (typeof left === 'number' && typeof right === 'number') {
    const scale = Math.max(1, Math.abs(left), Math.abs(right));
    const relative = Math.abs(left - right) / scale;
    if (relative > TOLERANCE) differences.push({ path, left, right, relative });
    return;
  }
  if (left && right && typeof left === 'object' && typeof right === 'object') {
    for (const key of new Set([...Object.keys(left), ...Object.keys(right)])) {
      numericDifference(left[key], right[key], path ? `${path}.${key}` : key, differences);
    }
    return;
  }
  if (!Object.is(left, right)) differences.push({ path, left, right });
}

function compareEntry(leftEntry, rightEntry) {
  const problems = [];
  for (const artifact of ['json', 'csv']) {
    if (leftEntry.raw_sha256[artifact] !== rightEntry.raw_sha256[artifact]) problems.push(artifact + ' raw digest mismatch');
    const a = leftEntry.canonical_sha256[artifact];
    const b = rightEntry.canonical_sha256[artifact];
    if (a !== b) problems.push(`${artifact} digest ${String(a).slice(0, 12)} != ${String(b).slice(0, 12)}`);
  }
  const diffs = [];
  numericDifference(leftEntry.metrics, rightEntry.metrics, 'metrics', diffs);
  for (const diff of diffs) problems.push(`${diff.path}: ${diff.left} vs ${diff.right}`);
  return problems;
}

function main() {
  const { directory, required } = options(process.argv.slice(2));
  const manifests = load(directory);
  console.log(`comparing ${manifests.length} manifest(s) in ${directory}`);
  for (const { name, manifest } of manifests) {
    console.log(`  ${name}: ${manifest.platform}/${manifest.arch} node ${manifest.node} moonc ${manifest.moonc}`);
  }
  const identities = new Set();
  const platforms = new Set();
  for (const { manifest } of manifests) {
    const id = `${manifest.platform}/${manifest.arch}`;
    if (identities.has(id)) throw new Error(`duplicate platform/arch manifest: ${id}`);
    identities.add(id);
    platforms.add(manifest.platform);
  }
  const missing = required.filter(p => !platforms.has(p));
  if (missing.length) throw new Error(`missing required platform(s): ${missing.join(', ')}`);
  if (manifests.length < 2) {
    console.log('only one platform present; nothing to compare');
    return 0;
  }

  let failures = 0;
  const reference = manifests[0];
  for (const candidate of manifests.slice(1)) {
    const label = `${reference.manifest.platform} vs ${candidate.manifest.platform}`;
    const problems = [];
    if (reference.manifest.fixtures.length !== candidate.manifest.fixtures.length) {
      problems.push(`fixture count ${reference.manifest.fixtures.length} != ${candidate.manifest.fixtures.length}`);
    }
    const byName = new Map(candidate.manifest.fixtures.map(e => [e.name, e]));
    for (const entry of reference.manifest.fixtures) {
      const other = byName.get(entry.name);
      if (!other) {
        problems.push(`fixture ${entry.name} is missing on ${candidate.manifest.platform}`);
        continue;
      }
      for (const p of compareEntry(entry, other)) problems.push(`${entry.name}: ${p}`);
    }
    if (problems.length === 0) {
      console.log(`${label}: identical (canonical ${reference.manifest.canonical_sha256.slice(0, 16)})`);
    } else {
      failures += problems.length;
      console.error(`${label}: ${problems.length} difference(s)`);
      for (const p of problems.slice(0, 20)) console.error(`  - ${p}`);
    }
  }
  return failures === 0 ? 0 : 1;
}

try {
  process.exitCode = main();
} catch (error) {
  console.error(`consistency check failed: ${error.message}`);
  process.exitCode = 1;
}
