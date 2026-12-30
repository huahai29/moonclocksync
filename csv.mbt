// CSV state machine adapted from huahai29/moonplacement (MIT).

///|
#derive(Eq)
priv enum CsvState {
  Start
  Bare
  Quoted
  Closed
}

///|
priv struct CsvRow {
  line : Int32
  width : Int32
  fields : Array[String]
}

///|
// Adapt the original string entry points to the same pull parser.
fn single_chunk(input : String) -> () -> String? raise ClockError {
  let mut ready = true
  () => {
    if ready {
      ready = false
      Some(input)
    } else {
      None
    }
  }
}

///|
// JS string builders may retain one node per fragment. Bound that cost
// for dense escapes or very small input chunks. Long plain fields take
// the span path without a copy through the encoder.
priv struct CsvFragments {
  complete : StringBuilder
  pending : StringBuilder
  mut count : Int32
}

///|
fn CsvFragments::new() -> CsvFragments {
  { complete: StringBuilder(), pending: StringBuilder(), count: 0, }
}

///|
fn CsvFragments::flush(self : CsvFragments) -> Unit {
  // A block consists only of complete scalar values. A BOM here is data.
  let block = self.pending.to_string()
  self.complete.write_string(
    @utf8.decode_lossy(@utf8.encode(block[:]), ignore_bom=false),
  )
  self.pending.reset()
  self.count = 0
}

///|
fn CsvFragments::push(self : CsvFragments, text : StringView) -> Unit {
  if text.length() > 4096 {
    if self.count > 0 {
      self.flush()
    }
    self.complete.write_view(text)
    return
  }
  self.pending.write_view(text)
  self.count += 1
  if self.count == 1024 {
    self.flush()
  }
}

///|
fn CsvFragments::take(self : CsvFragments) -> String {
  let text = self.complete.to_string() + self.pending.to_string()
  self.complete.reset()
  self.pending.reset()
  self.count = 0
  text
}

///|
// The large sync stream has only bounded identifiers and numeric fields.
// Permit unbounded leading and trailing spaces within the input budget.
// Once an overlong suffix of spaces has been discarded it must remain
// trailing. Any later non-space would make the trimmed value too long.
priv struct CsvCell {
  text : CsvFragments
  mut used : Int32
  mut limit : Int32
  mut trailing : Bool
}

///|
fn CsvCell::reset(self : CsvCell, limit : Int32) -> Unit {
  self.text.complete.reset()
  self.text.pending.reset()
  self.text.count = 0
  self.used = 0
  self.limit = limit
  self.trailing = false
}

///|
fn CsvCell::append(
  self : CsvCell,
  part : StringView,
  source : String,
  row : Int32,
) -> Unit raise ClockError {
  let limit = self.limit
  guard limit != 0 || self.used + part.length() <= 4_194_304 else {
    raise InvalidInput(source, "CSV field exceeds 4194304 UTF-16 code units")
  }
  if limit == 0 || (!self.trailing && self.used + part.length() <= limit) {
    self.text.push(part)
    self.used += part.length()
    return
  }
  if self.trailing && part.trim().is_empty() {
    return
  }
  let old = self.text.take().trim_start()
  let data = if old.is_empty() { part.trim_start() } else { part }
  let essential = data.trim_end()
  guard !self.trailing && old.length() + essential.length() <= limit else {
    raise InvalidInput(
      "\{source} line \{row}",
      "Trimmed CSV field exceeds \{limit} code units",
    )
  }
  self.text.push(old)
  self.trailing = old.length() + data.length() > limit
  let keep = if self.trailing { essential } else { data }
  self.text.push(keep)
  self.used = old.length() + keep.length()
}

///|
// Keep the incomplete field, its row and a projection mask. Callback errors
// stop the producer immediately. An empty chunk is data, never EOF.
fn scan_csv(
  next : () -> String? raise ClockError,
  source : String,
  keep : Array[String],
  emit : (CsvRow) -> Unit raise ClockError,
  large~ : Bool = false,
) -> Unit raise ClockError {
  let mut fields : Array[String] = []
  let cell : CsvCell = {
    text: CsvFragments::new(),
    used: 0,
    limit: 0,
    trailing: false,
  }
  let limits : Array[Int32] = []
  let mask : Array[Bool] = []
  let mut label_column = -1
  let mut column = 0
  let mut selected = true
  let mut state = Start
  let mut line = 1
  let mut row_line = 1
  let mut after_cr = false
  let mut units = 0
  let mut rows = 0
  let max_rows = if large { 1_000_000 } else { 100_000 }
  let max_units = if large { 134_217_728 } else { 8_388_608 }
  let mut nonblank = false
  while true {
    let chunk = next()
    // A synthetic newline flushes the last unterminated record without
    // treating a CR at a chunk boundary as a second newline.
    if chunk is None && state == Quoted {
      raise InvalidInput(source, "Unclosed quote from line \{row_line}")
    }
    let input = chunk.unwrap_or("\n")
    if chunk is Some(_) && input.length() > max_units - units {
      raise InvalidInput(source, "CSV exceeds \{max_units} code units")
    }
    // All syntax characters are ASCII. Scan UTF-16 code units and append
    // whole spans. Only an ASCII delimiter or a chunk end can cut a span,
    // never the middle of a surrogate pair.
    let mut start = 0
    for index in 0..<input.length() {
      let ch = input[index]
      if units == 0 && index == 0 && ch == '\u{FEFF}' {
        start = 1
        continue
      }
      if ch != '"' && ch != '\r' && ch != '\n' && (ch != ',' || state == Quoted) {
        after_cr = false
        if state == Closed {
          raise InvalidInput(
            source,
            "Expected comma or newline after quote on line \{line}",
          )
        }
        if !nonblank && column == 0 && ch != ' ' && ch != '\t' {
          nonblank = true
        }
        if state == Start {
          state = Bare
        }
        continue
      }
      if selected && start < index {
        cell.append(input[start:index], source, row_line)
      }
      start = index + 1
      if after_cr {
        after_cr = false
        if ch == '\n' {
          // CRLF counts as one physical line even when split across chunks.
          // Preserve both characters in identifiers, only labels use LF.
          if state == Quoted && selected && column != label_column {
            cell.append("\n", source, row_line)
          }
          continue
        }
      }
      match ch {
        '\r' | '\n' => {
          if state == Quoted {
            if selected {
              cell.append(
                if column == label_column || ch == '\n' {
                  "\n"
                } else {
                  "\r"
                },
                source,
                row_line,
              )
            }
          } else {
            if column != 0 || state == Closed || nonblank {
              if rows > max_rows {
                raise InvalidInput(source, "CSV exceeds \{max_rows} data rows")
              }
              if selected {
                fields.push(cell.text.take())
              }
              emit({ line: row_line, width: column + 1, fields, })
              if rows == 0 && !keep.is_empty() {
                for i, field in fields.iter2() {
                  let name = field.trim().to_owned()
                  if name == "event" {
                    label_column = i
                  }
                  mask.push(keep.contains(name))
                  if large {
                    limits.push(
                      match name {
                        "id" | "clock" => 128
                        "device_time_s" => MAX_NUMBER_UNITS
                        _ => 0
                      },
                    )
                  }
                }
              }
              rows += 1
              fields = []
            }
            cell.reset(if limits.is_empty() { 0 } else { limits[0] })
            nonblank = false
            column = 0
            selected = mask.is_empty() || mask[0]
            state = Start
            row_line = line + 1
          }
          line += 1
          after_cr = ch == '\r'
        }
        ',' => {
          if selected {
            fields.push(cell.text.take())
          }
          column += 1
          if column >= 256 {
            raise InvalidInput(source, "Line \{row_line} exceeds 256 columns")
          }
          cell.reset(if column < limits.length() { limits[column] } else { 0 })
          selected = mask.is_empty() || (column < mask.length() && mask[column])
          state = Start
        }
        _ =>
          match state {
            Start => state = Quoted
            Quoted => state = Closed
            Closed => {
              if selected {
                cell.append("\"", source, row_line)
              }
              state = Quoted
            }
            Bare =>
              raise InvalidInput(source, "Unexpected quote on line \{line}")
          }
      }
    }
    if selected && start < input.length() {
      cell.append(input[start:], source, row_line)
    }
    if chunk is None {
      break
    }
    units += input.length()
  }
}

///|
// Validate even columns the consumer ignores. Resolve a typed projection
// once, including for a valid header that is followed by no records.
fn[Schema] read_csv_rows(
  next : () -> String? raise ClockError,
  source : String,
  keep : Array[String],
  header : (Map[String, Int32]) -> Schema raise ClockError,
  consume : (Schema, Array[String], String) -> Unit raise ClockError,
  record_lines? : Array[Int32],
  large~ : Bool = false,
) -> Unit raise ClockError {
  let mut layout : Schema? = None
  let mut width = 0
  scan_csv(
    next,
    source,
    keep,
    row => {
      match layout {
        None => {
          let columns : Map[String, Int32] = Map([])
          let names : Map[String, Bool] = Map([])
          for i, field in row.fields.iter2() {
            let name = field.trim().to_owned()
            guard !name.is_empty() && !names.contains(name) else {
              // A duplicate column can occupy half the input. Report its
              // position without reflecting large strings or raw newlines.
              let detail = if name.length() <= 128 {
                " " + Json(name).stringify()
              } else {
                ""
              }
              raise InvalidInput(
                source,
                "Empty or duplicate CSV header at column \{i + 1}\{detail}",
              )
            }
            names.set(name, true)
            if keep.contains(name) {
              columns.set(name, columns.length())
            }
          }
          // Preserve the more specific duplicate-column diagnostic first.
          if row.fields.iter().any(s => s.length() > 65536) {
            raise InvalidInput(
              source, "CSV header name exceeds 65536 UTF-16 code units",
            )
          }
          width = row.width
          layout = Some(header(columns))
        }
        Some(schema) => {
          let here = "\{source} line \{row.line}"
          guard row.width == width else {
            raise InvalidInput(here, "Wrong number of CSV fields")
          }
          consume(schema, row.fields, here)
          if record_lines is Some(lines) {
            lines.push(row.line)
          }
        }
      }
    },
    large~,
  )
  guard layout is Some(_) else {
    raise InvalidInput(source, "Missing CSV header")
  }
}

///|
// The decimal parser stops accumulating large exponents at 65536.
// A longer mantissa could then cancel a truncated exponent and make
// overflow or underflow look like an ordinary time. This limit still
// accommodates the exact decimal expansion of every finite binary64.
const MAX_NUMBER_UNITS : Int32 = 4096

///|
fn read_timestamp(
  value : String,
  source : String,
  field~ : String = "device_time_s",
) -> Double raise ClockError {
  let text = value.trim()
  guard text.length() <= MAX_NUMBER_UNITS else {
    raise InvalidInput(
      source,
      "\{field} exceeds \{MAX_NUMBER_UNITS} characters",
    )
  }
  let time_s = @string.parse_double(text) catch {
    _ => raise InvalidInput(source, "Invalid \{field}")
  }
  guard time_s.is_finite() else {
    raise InvalidInput(source, "\{field} must be finite")
  }
  if time_s == 0.0 && nonzero_mantissa(text) {
    raise InvalidInput(source, "Nonzero \{field} underflowed to zero")
  }
  time_s
}

///|
// Exponent digits in a true zero, such as -0.00e-12, are insignificant.
fn nonzero_mantissa(value : StringView) -> Bool {
  for c in value {
    if c == 'e' || c == 'E' {
      break
    }
    if c >= '1' && c <= '9' {
      return true
    }
  }
  false
}
