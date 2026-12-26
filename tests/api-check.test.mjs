import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { checkFiles, compareApi } from '../scripts/check-api.mjs';

const sample = `package "org/clock"
import { "moonbitlang/core/json", }
pub fn convert(Array[Event], limit? : Double, checks~ : (Event, Event)) -> Double raise Failure
pub fn stream(() -> String? raise Failure) -> Iter[String]
pub(all) suberror Failure { BadInput(String, String) NoData }
#derive(Eq, @json.ToJson)
pub(all) enum State { Passed Failed(Int32) }
pub struct Event {
  time_s : Double
  outcomes : Array[State]?
}
pub fn Event::new(Double) -> Self
pub impl @json.FromJson for Event`;

test('allow independent declarations, order, comments, line wrapping and harmless spacing', () => {
  const current = sample
    .replace('time_s : Double', '// field documentation\n time_s:Double')
    .replace('Array[State]?', 'Array [ State ] ?')
    .replace('Eq, @json.ToJson', '@json.ToJson, Eq')
    .replace('() -> String?', ' ( )\n -> String ?')
    .replace('limit? : Double, checks~', 'limit ? : Double,\n checks ~')
    .replaceAll('\n', '\r\n');
  const result = compareApi(sample, current + '\npub fn inspect(State) -> Bool\npub struct Result { value : Double }');
  assert.deepEqual(result, { checked: 7, added: ['fn inspect', 'type Result'], issues: [] });
});

test('report named signatures, fields, payloads, visibility, derivations and implementations', () => {
  const edits = [
    ['"org/clock"', '"org/other"', 'changed package'],
    ['"moonbitlang/core/json"', '"other/json"', 'removed import'],
    ['pub fn Event::new(Double) -> Self', '', 'removed fn Event::new'],
    ['Event::new(Double)', 'Event::new(Double?)', 'changed fn Event::new'],
    ['limit? :', 'maximum? :', 'changed fn convert'],
    ['checks~', 'checks?', 'changed fn convert'],
    ['Double raise Failure', 'Double', 'changed fn convert'],
    ['String? raise Failure', 'String?', 'changed fn stream'],
    ['Array[State]?', 'Array[State?]', 'changed type Event.outcomes'],
    ['time_s : Double', 'mut time_s : Double', 'changed type Event.time_s'],
    ['time_s : Double', '', 'removed type Event.time_s'],
    ['time_s : Double', 'time_s : Double rate : Double', 'new member on existing type Event.rate'],
    ['pub struct Event', 'pub(all) struct Event', 'changed type Event'],
    ['#derive(Eq, @json.ToJson)', '#derive(Eq)', 'changed type State #derive'],
    ['Passed Failed(Int32)', 'Failed(Int32) Passed', 'changed type State variant sequence'],
    ['Failed(Int32)', 'Failed(Double)', 'changed type State.Failed'],
    ['Failed(Int32)', 'Failed(Int32) Unexpected', 'new member on existing type State.Unexpected'],
    ['BadInput(String, String)', 'BadInput(String)', 'changed type Failure.BadInput'],
    ['NoData', '', 'removed type Failure.NoData'],
    ['pub impl @json.FromJson for Event', '', 'removed impl @json.FromJson for Event'],
    ['pub struct Event', 'pub struct Measurement', 'removed type Event'],
  ];
  for (const [from, to, message] of edits) {
    const { issues } = compareApi(sample, sample.replace(from, to));
    assert.ok(issues.some(line => line.includes(message)), message + ' missing in ' + JSON.stringify(issues));
  }
  const both = sample.replace('limit?', 'budget?').replace('time_s : Double', 'time_s : Int32');
  assert.equal(compareApi(sample, both).issues.length, 2);
});

test('unknown, duplicate and incomplete declarations cannot pass silently', () => {
  for (const suffix of [
    'pub trait New {}', 'pub let metric : Double', '#alias(x)', 'pub struct New { x : Double',
    'pub fn new() -> Double!', 'pub fn new() -> Map[]', 'pub fn new(Double) ->',
    'pub fn Event::new(Double) -> Self', 'pub enum New { A A }', 'pub struct More { x : X x : Y }',
    'pub(all) enum New { ??? }', '#derive(Eq)', 'pub struct More { malformed }',
  ]) {
    assert.throws(() => compareApi(sample, sample + '\n' + suffix), Error, suffix);
  }
  assert.throws(() => compareApi('package "org/clock"', sample), /empty public interface/);
});

test('pin the published interface including in a clean checkout without Git history', t => {
  const root = mkdtempSync(join(tmpdir(), 'mcs-api-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(root, 'tests/api'), { recursive: true });
  const path = 'tests/api/0.15.0.mbti.txt';
  const pinned = join(root, path);
  const current = join(root, 'pkg.generated.mbti');
  const text = readFileSync(new URL('../' + path, import.meta.url), 'utf8').replaceAll('\r\n', '\n');
  assert.throws(() => checkFiles(root), /0\.15\.0\.mbti/);
  writeFileSync(pinned, text.replaceAll('\n', '\r\n'));
  assert.throws(() => checkFiles(root), /pkg\.generated\.mbti/);
  writeFileSync(current, text);
  assert.equal(checkFiles(root).checked, 172);

  mkdirSync(join(root, 'scripts'));
  const command = join(root, 'scripts/check-api.mjs');
  copyFileSync(new URL('../scripts/check-api.mjs', import.meta.url), command);
  const run = () => spawnSync(process.execPath, [command], { cwd: root, encoding: 'utf8' });
  assert.equal(run().status, 0);
  writeFileSync(current, text.replace('max_error_ms~ : Double', 'max_error_ms~ : String'));
  const result = run();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /changed fn SyncPolicy::new/);
  writeFileSync(pinned, text + '\n');
  assert.throws(() => checkFiles(root), /modified API baseline/);
});
