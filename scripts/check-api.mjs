// Compatibility of the root module's generated MoonBit interface. This is a
// deliberately small reader for the forms emitted by the pinned toolchain.
// Run "moon info" first. Unknown syntax must stop the gate, never disappear.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from './is-main.mjs';

const baselines = [
  ['0.15.0', 'f4b0d60566b986f25d42dd659c6cb42e56f9543c51857fbddd0e885fb2033db0'],
  ['0.16.0', '11cd6136b3e2ff2a7733f3fc857e99fcda75a1ca5795de7962615321763db73b'],
];

function tokens(text) {
  const result = [];
  const pattern = /\s+|\/\/[^\r\n]*|"[\w./-]+"|@\w+\.\w+|[A-Za-z_]\w*|::|->|[{}()[\]#,:~?]/y;
  while (pattern.lastIndex < text.length) {
    const offset = pattern.lastIndex;
    const token = pattern.exec(text)?.[0];
    if (!token) throw Error('unknown token near ' + JSON.stringify(text.slice(offset, offset + 40)));
    // moon info emits this marker when a struct cannot be destructured exhaustively.
    if (/^\/\/\s*private\s+fields\s*$/.test(token)) result.push('// private fields');
    else if (!/^\s|^\/\//.test(token)) result.push(token);
  }
  return result;
}

function insert(map, key, value) {
  if (map.has(key)) throw Error('duplicate declaration ' + key);
  map.set(key, value);
}

function parse(text) {
  const input = tokens(text);
  let i = 0;
  function accept(token) {
    if (input[i] !== token) return false;
    i++;
    return true;
  }
  function requireToken(test, what) {
    if (i >= input.length || !test(input[i])) {
      throw Error('expected ' + what + ' near ' + (input.slice(i, i + 6).join(' ') || 'end of interface'));
    }
    return input[i++];
  }
  const expect = token => requireToken(t => t === token, token);
  const id = () => requireToken(t => /^[A-Za-z_]/.test(t), 'identifier');
  const typeId = () => requireToken(t => /^[A-Z]/.test(t), 'type or variant');
  const name = () => input[i]?.startsWith('@') ? input[i++] : typeId();
  const path = () => requireToken(t => t.startsWith('"'), 'quoted package name');

  function list(open, close, read) {
    expect(open);
    const items = [];
    while (input[i] !== close) {
      items.push(read());
      if (!accept(',')) break;
    }
    expect(close);
    return items;
  }

  function signature() {
    const parts = list('(', ')', () => {
      if (['?', '~'].includes(input[i + 1]) && input[i + 2] === ':') {
        const label = id() + input[i++];
        expect(':');
        return label + ' : ' + type();
      }
      return type();
    });
    return '(' + parts.join(', ') + ')';
  }

  function returns() {
    expect('->');
    return ' -> ' + type() + (accept('raise') ? ' raise ' + name() : '');
  }

  function type() {
    if (input[i] === '(') {
      const tuple = signature();
      if (input[i] === '->') return tuple + returns();
      return tuple + (accept('?') ? '?' : '');
    }
    let result = name();
    if (input[i] === '[') {
      const args = list('[', ']', type);
      if (!args.length) throw Error('empty type parameters');
      result += '[' + args.join(', ') + ']';
    }
    return result + (accept('?') ? '?' : '');
  }

  expect('package');
  const pkg = path();
  const imports = accept('import') ? list('{', '}', path) : [];
  const entries = new Map();
  while (i < input.length) {
    let derives = [];
    if (accept('#')) {
      expect('derive');
      derives = list('(', ')', name).sort();
      if (!derives.length || new Set(derives).size !== derives.length) throw Error('invalid derive list');
    }
    expect('pub');
    if (!derives.length && accept('fn')) {
      const key = 'fn ' + id() + (accept('::') ? '::' + id() : '');
      insert(entries, key, { signature: signature() + returns() });
    } else if (!derives.length && accept('impl')) {
      const trait = name();
      expect('for');
      insert(entries, 'impl ' + trait + ' for ' + typeId(), {});
    } else {
      let access = 'pub';
      if (accept('(')) {
        expect('all');
        expect(')');
        access = 'pub(all)';
      }
      const kind = requireToken(t => ['struct', 'enum', 'suberror'].includes(t), 'struct, enum or suberror');
      const key = 'type ' + typeId();
      const members = new Map();
      let privateFields = false;
      expect('{');
      while (!accept('}')) {
        if (kind === 'struct') {
          if (accept('// private fields')) {
            if (privateFields) throw Error('duplicate private fields marker for ' + key);
            privateFields = true;
            continue;
          }
          const mutable = accept('mut') ? 'mut ' : '';
          const field = id();
          expect(':');
          insert(members, field, mutable + type());
        } else {
          const variant = typeId();
          insert(members, variant, input[i] === '(' ? signature() : 'no payload');
        }
      }
      if (kind !== 'struct' && !members.size) throw Error('no variants for ' + key);
      insert(entries, key, { signature: access + ' ' + kind, derives, members, privateFields });
    }
  }
  if (!entries.size) throw Error('empty public interface');
  return { pkg, imports, entries };
}

export function compareApi(previous, current) {
  const old = parse(previous);
  const now = parse(current);
  const issues = [];
  const added = [...now.entries.keys()].filter(key => !old.entries.has(key));
  function check(key, a, b) {
    if (a !== b) issues.push('changed ' + key + ' [' + a + '] -> [' + b + ']');
  }
  check('package', old.pkg, now.pkg);
  for (const dep of old.imports) {
    if (!now.imports.includes(dep)) issues.push('removed import ' + dep);
  }
  for (const [key, before] of old.entries) {
    const after = now.entries.get(key);
    if (!after) {
      issues.push('removed ' + key);
      continue;
    }
    check(key, before.signature, after.signature);
    if (!before.members) continue;
    check(key + ' private fields', before.privateFields, after.privateFields);
    // Additional value comparisons and debugging do not remove any old trait.
    const preserved = after.derives.filter(t => before.derives.includes(t) || !['Eq', '@debug.Debug'].includes(t));
    check(key + ' #derive', before.derives.join(', '), preserved.join(', '));
    if (!before.signature.endsWith('struct') && before.members.size === after.members.size) {
      check(key + ' variant sequence', [...before.members.keys()].join(', '),
        [...after.members.keys()].join(', '));
    }
    for (const [field, value] of before.members) {
      const label = key + '.' + field;
      if (!after.members.has(field)) issues.push('removed ' + label);
      else check(label, value, after.members.get(field));
    }
    for (const field of after.members.keys()) {
      if (!before.members.has(field)) issues.push('new member on existing ' + key + '.' + field);
    }
  }
  return { checked: old.entries.size, added, issues };
}

export function checkFiles(root) {
  const read = path => readFileSync(resolve(root, path), 'utf8').replaceAll('\r\n', '\n');
  const pinned = baselines.map(([baseline, digest]) => {
    const base = read('tests/api/' + baseline + '.mbti.txt');
    if (createHash('sha256').update(base).digest('hex') !== digest) {
      throw Error('modified API baseline ' + baseline);
    }
    return { baseline, base };
  });
  const current = read('pkg.generated.mbti');
  return pinned.map(({ baseline, base }) => {
    const result = compareApi(base, current);
    if (result.issues.length) throw Error('Against ' + baseline + '\n' + result.issues.join('\n'));
    return { baseline, ...result };
  });
}

if (isMain(import.meta)) {
  try {
    const results = checkFiles(fileURLToPath(new URL('../', import.meta.url)));
    for (const { baseline, checked, added } of results) {
      console.log('Root API compatible with ' + baseline + ' (' + checked + ' declarations).');
      for (const key of added) console.log('  + ' + key);
    }
  } catch (error) {
    console.error('Root API check failed\n' + error.message);
    process.exitCode = 1;
  }
}
