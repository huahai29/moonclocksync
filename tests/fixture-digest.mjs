import { createHash } from 'node:crypto';

export function fixtureDigest(entries) {
  const text = entries.map(e => [e.name, e.canonical_sha256.json, e.canonical_sha256.csv,
    e.raw_sha256.json, e.raw_sha256.csv]);
  return createHash('sha256').update(JSON.stringify(text)).digest('hex');
}

// Parse complete records. Preserve the spelling of identifiers and labels,
// even if they look numeric, and distinguish embedded from record newlines.
export function canonicalCsv(text) {
  const numeric = new Set(['aligned_time_s','device_time_s','earliest_s','latest_s','worst_error_ms']);
  const records = [];
  let quoted = false, closed = false, field = '', row = [];
  for (let i = 0; i < text.length; ++i) {
    const c = text[i];
    if (quoted) {
      if (c !== '"') field += c;
      else if (text[i+1] === '"') { field += '"'; i++; }
      else { quoted = false; closed = true; }
    } else if (c === ',' || c === '\r' || c === '\n') {
      row.push(field);
      field = '';
      closed = false;
      if (c !== ',') {
        records.push(row);
        row = [];
        if (c === '\r' && text[i+1] === '\n') i++;
      }
    } else if (closed || (c === '"' && field)) throw Error('malformed output CSV');
    else if (c === '"') quoted = true;
    else field += c;
  }
  if (quoted) throw Error('unterminated output CSV');
  if (row.length || field || closed) records.push([...row, field]);
  const [header, ...data] = records;
  if (!header || new Set(header).size !== header.length) throw Error('invalid CSV header');
  for (const cells of data) {
    if (cells.length !== header.length) throw Error('unexpected CSV width');
    for (let j = 0; j < cells.length; ++j) {
      if (!numeric.has(header[j]) || cells[j] === '') continue;
      const n = Number(cells[j]);
      if (!Number.isFinite(n) || !cells[j].trim()) throw Error('invalid timeline number');
      cells[j] = n;
    }
  }
  return JSON.stringify(records);
}
