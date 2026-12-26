// Generate the quick reference from compiled MoonBit help. Every example
// is executed with an argument vector in a private directory, without a shell.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const doc = join(root, 'docs/命令速查.md');
const write = process.argv[2] === '--write';
assert.equal(process.argv.length, write ? 3 : 2, 'usage: node tests/help-check.mjs [--write]');
const moon = process.env.MOON || (process.platform === 'win32' ? 'moon.exe' : 'moon');
const build = spawnSync(moon, ['build', '--target', 'js', '--release', 'cmd/main'], {
  cwd: root, encoding: 'utf8', timeout: 120_000,
});
assert.equal(build.status, 0, build.stderr);
const cli = join(root, '_build/js/release/build/cmd/main/main.js');

function run(cwd, args, code = 0) {
  const result = spawnSync(process.execPath, [cli, ...args], { cwd, encoding: 'utf8', timeout: 30_000 });
  assert.equal(result.status, code, args.join(' ') + '\n' + result.stderr);
  if (code === 2) assert.equal(result.stdout, '');
  return result.stdout;
}

const inline = value => '`' + value + '`';
const invocation = args => 'moon run --target js cmd/main -- ' + args.join(' ');

function markdown(index) {
  const lines = [
    '<!-- Generated from help --json by node tests/help-check.mjs --write -->',
    '# MoonClockSync 命令速查', '',
    '在源码根目录运行下列示例，需要 MoonBit SDK 和 Node.js 22.3+。示例使用合成数据。请为所有输出选择未使用的文件名。', '',
    '```sh', invocation(['help', 'sync']), invocation(['help', '--json']), '```', '',
    '也可以用 `sync --help` 或 `--help sync` 查看同一条命令。`help --json` 返回版本、命令、参数、退出码和可直接传递给进程的示例参数数组。`setup` 非空时先运行准备命令，再运行 `example`。', '',
    '| 命令 | 用途 |', '| --- | --- |',
    ...index.commands.map(c => '| [' + inline(c.name) + '](#' + c.name + ') | ' + c.summary + ' |'),
    '', '## 输入、输出与退出码', '', index.units, '',
    ...index.reports.split('\n').map(line => '- ' + line.replace(/--[a-z-]*\b|--(?= )/g, inline)),
    '- 导出时间轴时用 `--receipt` 将回执加入 JSON 报告。详见[CLI 安全交付](CLI安全交付.md)。', '',
    '| 退出码 | 含义 |', '| ---: | --- |',
    ...Object.entries(index.exit_codes).map(([n, text]) => '| ' + n + ' | ' + text + ' |'),
    '', '方括号表示可选项，竖线表示互斥选项。各命令后列出可用参数，组合条件见说明和[接口契约](接口契约.md)。',
  ];
  for (const cmd of index.commands) {
    const syntax = [cmd.name, cmd.arguments].filter(Boolean).join(' ');
    const examples = [cmd.setup, cmd.example].filter(args => args.length).map(invocation);
    const opts = cmd.options.filter(opt => !['--report-out FILE', '--portable-output'].includes(opt));
    lines.push('', '## ' + cmd.name, '', '**' + cmd.summary + '**', '', inline(syntax), '');
    if (opts.length) lines.push('可选参数包括 ' + opts.map(inline).join('、') + '。', '');
    lines.push(cmd.note.replace(/--[a-z-]+\b/g, inline), '', '退出码为 ' + cmd.exit_codes.map(inline).join('、') + '。',
      '', '```sh', ...examples, '```');
  }
  return lines.join('\n') + '\n';
}

function checkExamples(work, index) {
  const names = new Set();
  for (const c of index.commands) {
    assert.match(c.name, /^[a-z]+(-[a-z]+)*$/);
    assert(!names.has(c.name), c.name);
    names.add(c.name);
    assert.equal(c.example[0], c.name);
    assert.equal(c.options.length, new Set(c.options).size);
    for (const code of c.exit_codes) assert(Object.hasOwn(index.exit_codes, code));
    const text = run(work, ['help', c.name]);
    assert(text.includes(c.summary) && text.includes(c.arguments) && text.includes(c.note));
    const cwd = join(work, c.name);
    mkdirSync(join(cwd, 'examples'), { recursive: true });
    for (const args of [c.setup, c.example]) {
      if (!args.length) continue;
      assert(text.includes(invocation(args)));
      for (const arg of args) {
        assert.match(arg, /^(?:(?:examples\/)?[A-Za-z0-9.][A-Za-z0-9.-]*|--[a-z-]+)$/);
        assert(!arg.includes('..'));
        if (arg.startsWith('examples/')) copyFileSync(join(root, arg), join(cwd, arg));
      }
      const output = run(cwd, args);
      if (args === c.setup) {
        assert.equal(output, '');
        continue;
      }
      if (c.name === 'help') {
        assert.equal(output, run(work, ['sync', '--help']));
      } else {
        const report = JSON.parse(output);
        assert.deepEqual(report.generator, index.generator);
        if (c.name === 'verify-receipt') assert.equal(report.passed, true);
        if (c.name === 'verify-edges') assert.equal(report.verification.matched_pulses, 9);
      }
    }
  }
  // A removed command must trigger review even if the reference was regenerated.
  assert.equal(names.size, 20);
  // Derive the complete set of options from the parser. A newly added option
  // needs a discoverable entry even if its new placement is optional.
  const flags = text => text.match(/--[a-z][-a-z]*\b/g) ?? [];
  const advertised = new Set(index.commands.flatMap(c => flags([c.arguments, ...c.options].join(' '))));
  const parser = ['plan', 'options'].map(n => readFileSync(join(root, 'cmd/main', n + '.mbt'), 'utf8')).join('\n');
  const declared = new Set([...parser.matchAll(/"(--[a-z][-a-z]*)"/g)].map(m => m[1]));
  declared.add('--json');
  assert.deepEqual(advertised, declared);
  const syntax = run(work, ['--help']);
  for (const name of names) assert(syntax.includes('  ' + name));
  assert.equal(run(work, ['--help', 'sync']), run(work, ['sync', '--help']));
  for (const args of [['help', 'unknown'], ['unknown', '--help'], ['help', 'sync', 'extra']]) run(work, args, 2);

  // A literal filename or option value must not be mistaken for a help request.
  const inputs = ['examples/reference.csv', 'examples/device.csv'];
  copyFileSync(join(root, inputs[0]), join(work, '--help'));
  const ref = JSON.parse(run(work, ['verify', '--', '--help', join(root, inputs[1])]));
  assert.equal(ref.matched_pulses, 10);
  writeFileSync(join(work, '--help'), '{}');
  const config = JSON.parse(run(work, ['verify', '--config', '--help', ...inputs.map(f => join(root, f))]));
  assert.deepEqual(config, ref);
}

const work = realpathSync(mkdtempSync(join(tmpdir(), 'moonclocksync-help-')));
try {
  const index = JSON.parse(run(work, ['help', '--json']));
  assert.equal(index.schema_version, 1);
  assert.equal(index.version, run(work, ['--version']).trim());
  assert.equal(index.version, index.generator.version);
  checkExamples(work, index);
  const expected = markdown(index);
  if (write) writeFileSync(doc, expected, 'utf8');
  assert.equal(readFileSync(doc, 'utf8').replaceAll('\r\n', '\n'), expected,
    '命令速查已过期，请在源码根目录运行 node tests/help-check.mjs --write');
  console.log('Verified ' + index.commands.length + ' help entries, executable examples and Markdown reference.');
} finally {
  rmSync(work, { recursive: true, force: true });
}
